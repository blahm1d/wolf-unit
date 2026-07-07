#!/usr/bin/env bash
# Run the Wolf boot smoke (real TMS34010 core + wolf_memsys) under Questa FSE.
#   ./run_questa_wolf_boot.sh
# The core needs Questa (SV struct-literals iverilog can't parse). See run_questa.sh.
set -e
TB="tb_wolf_boot_memsys"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CORE="$ROOT/rtl/tms34010"

find_bin() {
  local name="$1"; local env="$2"
  if [ -n "$env" ] && [ -x "$env" ]; then echo "$env"; return; fi
  for d in \
    /c/altera_pro/*/questa_fse/win64 /c/intelFPGA_pro/*/questa_fse/win64 \
    /c/altera/*/questa_fse/win64     /c/intelFPGA/*/questa_fse/win64 ; do
    [ -x "$d/$name.exe" ] && { echo "$d/$name"; return; }
    [ -x "$d/$name" ]     && { echo "$d/$name"; return; }
  done
  local p; p="$(command -v "$name" 2>/dev/null || true)"
  case "$p" in *modelsim_ase*) p="";; esac
  [ -n "$p" ] && echo "$p"
}
VLIB="$(find_bin vlib "$VLIB")"; VLOG="$(find_bin vlog "$VLOG")"; VSIM="$(find_bin vsim "$VSIM")"
if [ -z "$VLOG" ] || [ -z "$VSIM" ]; then
  echo "ERROR: Questa (vlog/vsim) not found. Use Questa FPGA Starter Edition."; exit 1
fi
echo "using: $VLOG"
unset LM_LICENSE_FILE MGLS_LICENSE_FILE
# Questa FSE 25.1std uses SALT licensing. Default to the machine's free FSE license
# files (Altera Self-Service Licensing) unless the caller already set SALT_LICENSE_SERVER.
: "${SALT_LICENSE_SERVER:=C:\\altera\\LR-175212_License.dat;C:\\altera\\LR-175213_License.dat}"
export SALT_LICENSE_SERVER

VLOG_FLAGS="-sv -quiet -svinputport=var ${EXTRA_VLOG:-}"

cd "$ROOT/sim"
rm -rf work; "$VLIB" work >/dev/null

# core pkg first, then all core rtl, then wolf_pkg + the wolf blocks + the TB.
SRC=( "$CORE/rtl/tms34010_pkg.sv" )
while IFS= read -r f; do SRC+=( "$f" ); done < <(find "$CORE/rtl" -name '*.sv' ! -name 'tms34010_pkg.sv' | sort)
SRC+=( "$ROOT/rtl/pkg/wolf_pkg.sv" \
       "$ROOT/rtl/wolf/wolf_mem.sv" "$ROOT/rtl/wolf/wolf_dma.sv" "$ROOT/rtl/wolf/wolf_memsys.sv" \
       "$ROOT/sim/$TB.sv" )

echo "compiling ${#SRC[@]} sources ..."
"$VLOG" $VLOG_FLAGS "${SRC[@]}"

echo "simulating $TB ..."
"$VSIM" -c -quiet -do "run -all; quit" "$TB" 2>&1 | grep -iE "PASS|FAIL|FRONTIER|golden|NOTE|----|Error|license"
