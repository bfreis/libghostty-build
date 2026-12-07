#!/usr/bin/env bash
# Fail if an aarch64 ELF file contains any SVE instruction.
#
# The linux-arm64 library must run on arm64 CPUs without SVE (for example
# a Neoverse V2 VM that doesn't expose it). Disassemble it and look for
# instructions that name an SVE vector register (z0-z31) or predicate
# register (p0-p15), plus the SVE instructions that name neither (vector
# length queries and FFR access). Any match fails the check.
set -euo pipefail

lib="${1:?usage: check-no-sve.sh <library.so>}"

if command -v llvm-objdump >/dev/null 2>&1; then
  dis=(llvm-objdump -d --no-show-raw-insn)
else
  dis=(objdump -d --no-show-raw-insn)
fi
echo "disassembler: ${dis[*]} ($("${dis[0]}" --version | head -n1))"

out="$(mktemp)"
"${dis[@]}" "$lib" > "$out"
total="$(grep -cE '^[[:space:]]+[0-9a-f]+:' "$out" || true)"
echo "instructions disassembled: $total"
[[ "$total" -gt 1000 ]] || { echo "disassembly looks empty" >&2; exit 1; }

# Operands only (after the mnemonic), so labels and symbol names don't match.
# z registers: z0-z31 with an element suffix or as a bare register; p
# registers: p0-p15 with /z, /m or an element suffix (bare pN would also
# match the prfm hint names, which never use these forms).
sve="$(grep -E '^[[:space:]]+[0-9a-f]+:' "$out" | grep -E \
  -e $'\t[a-z0-9.]+\t(.*[^[:alnum:]_])?z([0-9]|[12][0-9]|3[01])(\\.[bhsdq]|\\[|[[:space:],}]|$)' \
  -e $'\t[a-z0-9.]+\t(.*[^[:alnum:]_])?p([0-9]|1[0-5])(/[zm]|\\.[bhsdq])' \
  -e $'\t(rdvl|addvl|addpl|cnt[bhwd]|inc[bhwd]|dec[bhwd]|sqinc[bhwd]|uqinc[bhwd]|sqdec[bhwd]|uqdec[bhwd]|setffr|rdffr|rdffrs|wrffr)(\t|$)' \
  || true)"

if [[ -n "$sve" ]]; then
  count="$(wc -l <<<"$sve" | tr -d ' ')"
  echo "found $count SVE instructions in $lib; first 20:" >&2
  head -n 20 <<<"$sve" >&2
  # Name the functions they are in.
  addrs="$(awk '{sub(":","",$1); print $1}' <<<"$sve")"
  echo "functions containing them (instruction count, function):" >&2
  awk -v list="$addrs" '
    BEGIN { n = split(list, a, "\n"); for (i = 1; i <= n; i++) want[a[i]] = 1 }
    /^[0-9a-f]+ <.*>:$/ { fn = $2; next }
    { addr = $1; sub(":", "", addr); if (addr in want) count[fn]++ }
    END { for (f in count) printf "  %5d %s\n", count[f], f }
  ' "$out" | sort -rn >&2
  exit 1
fi
echo "no SVE instructions found"
