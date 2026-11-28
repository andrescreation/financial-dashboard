#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "=== [Gate] Running Anti-Malware, Anti-Obfuscation & Anti-Injection Scan ==="
FAIL=0

# 1. Forbidden Dropped Files & Directories
echo "[1/4] Checking for forbidden dropped files, IDE configs, and unauthorized binaries/scripts..."
FORBIDDEN_DIRS=(".vscode" ".idea")
for dir in "${FORBIDDEN_DIRS[@]}"; do
  if [ -d "$dir" ]; then
    echo "ERROR: Forbidden directory detected: $dir"
    FAIL=1
  fi
done

FORBIDDEN_EXTS=("*.bat" "*.cmd" "*.ps1" "*.vbs" "*.exe" "*.dll" "*.scr" "*.msi" "*.com" "*.pif")
for ext in "${FORBIDDEN_EXTS[@]}"; do
  FOUND=$(find . -path ./node_modules -prune -o -path ./.next -prune -o -path ./.git -prune -o -iname "$ext" -print)
  if [ -n "$FOUND" ]; then
    echo "ERROR: Forbidden executable/script artifact detected ($ext):"
    echo "$FOUND"
    FAIL=1
  fi
done

UNAUTH_SH=$(find . -path ./node_modules -prune -o -path ./.next -prune -o -path ./.git -prune -o -path ./scripts -prune -o -name "*.sh" -print)
if [ -n "$UNAUTH_SH" ]; then
  echo "ERROR: Unauthorized .sh script outside scripts/ directory:"
  echo "$UNAUTH_SH"
  FAIL=1
fi

# 2. Remote Code Injection & Arbitrary Execution
echo "[2/4] Scanning source files for remote code injection and arbitrary execution patterns..."
SOURCE_FILES=$(find app components hooks lib -type f \( -name "*.ts" -o -name "*.tsx" -o -name "*.js" -o -name "*.jsx" -o -name "*.mjs" \) 2>/dev/null || true)

if [ -n "$SOURCE_FILES" ]; then
  INJECTION_MATCHES=$(grep -En '\beval\s*\(|new\s+Function\s*\(|child_process|execSync|spawnSync|setTimeout\s*\(\s*["'\''`]|setInterval\s*\(\s*["'\''`]|curl\s+.*\|\s*(ba)?sh|wget\s+.*\|\s*(ba)?sh' $SOURCE_FILES || true)
  if [ -n "$INJECTION_MATCHES" ]; then
    echo "ERROR: Arbitrary code execution / injection pattern detected:"
    echo "$INJECTION_MATCHES"
    FAIL=1
  fi

  # Check dangerouslySetInnerHTML outside of audited chart.tsx CSS variable injection
  UNSAFE_INNER_HTML=$(grep -En 'dangerouslySetInnerHTML' $SOURCE_FILES | grep -v 'components/ui/chart.tsx' || true)
  if [ -n "$UNSAFE_INNER_HTML" ]; then
    echo "ERROR: Unaudited dangerouslySetInnerHTML usage detected:"
    echo "$UNSAFE_INNER_HTML"
    FAIL=1
  fi
fi

# 3. Obfuscated or Malformed Code
echo "[3/4] Scanning for hex/unicode escape chains, base64 exec, Trojan-Source characters, and long obfuscated blobs..."
if [ -n "$SOURCE_FILES" ]; then
  OBFUSCATED_ESCAPES=$(grep -En '(\\x[0-9a-fA-F]{2}){8,}|(\\u00[0-9a-fA-F]{2}){8,}|atob\s*\(.*eval|Buffer\.from\s*\(.*base64.*eval' $SOURCE_FILES || true)
  if [ -n "$OBFUSCATED_ESCAPES" ]; then
    echo "ERROR: Obfuscated escape chain or base64 code execution detected:"
    echo "$OBFUSCATED_ESCAPES"
    FAIL=1
  fi

  # Trojan Source bidirectional Unicode characters (U+202A..U+202E, U+2066..U+2069)
  BIDI_MATCHES=$(LC_ALL=C grep -En $'[\xE2\x80\xAA-\xE2\x80\xAE\xE2\x81\xA6-\xE2\x81\xA9]' $SOURCE_FILES || true)
  if [ -n "$BIDI_MATCHES" ]; then
    echo "ERROR: Trojan-Source bidirectional Unicode control characters detected:"
    echo "$BIDI_MATCHES"
    FAIL=1
  fi

  # Single-line obfuscated blobs (>4,000 chars)
  for f in $SOURCE_FILES; do
    MAX_LEN=$(awk '{ if (length($0) > max) max = length($0) } END { print max+0 }' "$f")
    if [ "$MAX_LEN" -gt 4000 ]; then
      echo "ERROR: Single-line obfuscated blob (>4000 chars, max=${MAX_LEN}) detected in $f"
      FAIL=1
    fi
  done
fi

# 4. Supply-Chain & Secret Leaks
echo "[4/4] Auditing package.json lifecycle hooks, pnpm-lock.yaml URLs, and secret prefixes..."
if grep -Eq '"(preinstall|install|postinstall)"\s*:' package.json; then
  echo "ERROR: Forbidden lifecycle hook (preinstall/install/postinstall) in package.json"
  FAIL=1
fi

if [ -f "pnpm-lock.yaml" ]; then
  BAD_LOCK_URLS=$(grep -En 'tarball:\s*http://|git\+(http|ssh)://|github:' pnpm-lock.yaml || true)
  if [ -n "$BAD_LOCK_URLS" ]; then
    echo "ERROR: Non-HTTPS or untrusted tarball/git resolution in pnpm-lock.yaml:"
    echo "$BAD_LOCK_URLS"
    FAIL=1
  fi
fi

SECRET_MATCHES=$(grep -En 'sk_live_[0-9a-zA-Z]+|SUPABASE_SERVICE_ROLE_KEY\s*=\s*["'\''][^"'\'']+["'\'']|ghp_[0-9a-zA-Z]{20,}|AIza[0-9A-Za-z\-_]{35}|-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----' $SOURCE_FILES package.json next.config.mjs 2>/dev/null || true)
if [ -n "$SECRET_MATCHES" ]; then
  echo "ERROR: Hardcoded secret prefix detected:"
  echo "$SECRET_MATCHES"
  FAIL=1
fi

if [ "$FAIL" -ne 0 ]; then
  echo "=== [Gate] FAILED: Security violations found ==="
  exit 1
fi

echo "=== [Gate] PASSED: 0 malware, obfuscation, injection, or supply-chain violations ==="
exit 0
