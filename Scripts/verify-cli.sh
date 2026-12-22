#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if [[ -n "${WQHD_INSPECT_BIN:-}" ]]; then
  BIN="$WQHD_INSPECT_BIN"
else
  swift build --product wqhd-inspect
  BIN="$ROOT/.build/debug/wqhd-inspect"
fi

if [[ ! -x "$BIN" ]]; then
  echo "找不到可执行文件：$BIN" >&2
  exit 90
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo "需要 Python 3 生成确定性合成输入。" >&2
  exit 91
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

python3 - "$TMP" <<'PY'
import pathlib
import sys

root = pathlib.Path(sys.argv[1])

# Minimal 64-bit little-endian Mach-O header with zero load commands.
data = bytearray([0xcf, 0xfa, 0xed, 0xfe])
for value in (0x0100000c, 0, 2, 0, 0, 0, 0):
    data.extend(value.to_bytes(4, "little"))
(root / "valid-macho.bin").write_bytes(data)

# Valid Mach-O magic followed by a truncated header.
(root / "truncated-macho.bin").write_bytes(bytes([0xcf, 0xfa, 0xed, 0xfe]))

with (root / "oversized.bin").open("wb") as stream:
    stream.truncate(64 * 1024 * 1024 + 1)
PY

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

run_case() {
  local expected="$1"
  local name="$2"
  shift 2

  local stdout="$TMP/$name.stdout"
  local stderr="$TMP/$name.stderr"
  local actual

  set +e
  "$BIN" "$@" >"$stdout" 2>"$stderr"
  actual=$?
  set -e

  [[ "$actual" -eq "$expected" ]] || fail "$name 退出码：预期 $expected，实际 $actual"
  printf '%s\n' "$name" >"$TMP/$name.passed"
}

# Success: machine-readable JSON must be the only stdout content.
run_case 0 json-success --json "$TMP/valid-macho.bin"
[[ ! -s "$TMP/json-success.stderr" ]] || fail "JSON成功路径的stderr应为空"
python3 - "$TMP/json-success.stdout" <<'PY'
import json
import pathlib
import sys

report = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
assert report["schemaVersion"] == 1, report
assert report["kind"] == "Mach-O", report
assert isinstance(report["findings"], list), report
PY

# Success: human-readable report goes to stdout, diagnostics stay empty.
run_case 0 text-success --text "$TMP/valid-macho.bin"
[[ -s "$TMP/text-success.stdout" ]] || fail "文本成功路径stdout为空"
[[ ! -s "$TMP/text-success.stderr" ]] || fail "文本成功路径stderr应为空"

# Usage error: diagnostics only on stderr.
run_case 2 usage-error
[[ ! -s "$TMP/usage-error.stdout" ]] || fail "参数错误污染stdout"
[[ -s "$TMP/usage-error.stderr" ]] || fail "参数错误缺少stderr诊断"

# Default format and explicit option terminator accept a path beginning with '-'.
run_case 0 default-text "$TMP/valid-macho.bin"
[[ -s "$TMP/default-text.stdout" ]] || fail "默认文本路径stdout为空"
[[ ! -s "$TMP/default-text.stderr" ]] || fail "默认文本路径stderr应为空"

cp "$TMP/valid-macho.bin" "$TMP/-filename"
(cd "$TMP" && run_case 0 dash-path -- "-filename")
[[ -s "$TMP/dash-path.stdout" ]] || fail "--后路径stdout为空"

# Unknown and duplicate format options are usage errors.
run_case 2 unknown-flag --unknown
[[ ! -s "$TMP/unknown-flag.stdout" ]] || fail "未知参数污染stdout"
[[ -s "$TMP/unknown-flag.stderr" ]] || fail "未知参数缺少stderr诊断"
run_case 2 duplicate-format --text --json "$TMP/valid-macho.bin"
[[ ! -s "$TMP/duplicate-format.stdout" ]] || fail "重复格式参数污染stdout"
[[ -s "$TMP/duplicate-format.stderr" ]] || fail "重复格式参数缺少stderr诊断"

# Missing, empty and multiple paths are usage errors.
run_case 2 missing-path --text
run_case 2 empty-path ""
run_case 2 multiple-path "$TMP/valid-macho.bin" "$TMP/valid-macho.bin"
[[ ! -s "$TMP/missing-path.stdout" && -s "$TMP/missing-path.stderr" ]] || fail "缺少路径的输出通道错误"
[[ ! -s "$TMP/empty-path.stdout" && -s "$TMP/empty-path.stderr" ]] || fail "空路径的输出通道错误"
[[ ! -s "$TMP/multiple-path.stdout" && -s "$TMP/multiple-path.stderr" ]] || fail "多路径的输出通道错误"

# Unicode and spaces in file paths remain valid.
cp "$TMP/valid-macho.bin" "$TMP/路径 with spaces.bin"
run_case 0 unicode-space-path "$TMP/路径 with spaces.bin"
[[ -s "$TMP/unicode-space-path.stdout" && ! -s "$TMP/unicode-space-path.stderr" ]] || fail "Unicode/空格路径输出通道错误"

# File-open error: diagnostics only on stderr.
run_case 3 read-error "$TMP/does-not-exist.bin"
[[ ! -s "$TMP/read-error.stdout" ]] || fail "读取错误污染stdout"
[[ -s "$TMP/read-error.stderr" ]] || fail "读取错误缺少stderr诊断"

# Malformed/truncated Mach-O: inspection error code 4.
run_case 4 inspection-error "$TMP/truncated-macho.bin"
[[ ! -s "$TMP/inspection-error.stdout" ]] || fail "检查错误污染stdout"
[[ -s "$TMP/inspection-error.stderr" ]] || fail "检查错误缺少stderr诊断"

# Input limit: 64 MiB + 1 byte must fail before parsing.
run_case 3 oversized-input "$TMP/oversized.bin"
[[ ! -s "$TMP/oversized-input.stdout" ]] || fail "超限错误污染stdout"
[[ -s "$TMP/oversized-input.stderr" ]] || fail "超限错误缺少stderr诊断"

echo "CLI进程级验收脚本已覆盖14组场景；本脚本尚未运行。"
