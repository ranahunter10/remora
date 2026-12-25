#!/bin/bash
# Rebuild the tools this project was developed with, on Ubuntu 24.04.
# Each step was run by hand on 24 and 25 December 2026. The script as a whole has not
# been run from start to finish on a clean machine yet.
#
# Usage: tools/setup_workspace.sh [folder]     (default: ~/remora-tools)
# Afterwards: source <folder>/env.sh
set -e
T=${1:-$HOME/remora-tools}; mkdir -p "$T/bin" "$T/yw"; cd "$T"
sudo apt-get install -y iverilog verilator yosys sigrok-cli z3 git cmake g++ swig bison flex tcl-dev libeigen3-dev autoconf automake libtool python3-venv

# simulation and proofs
python3 -m venv venv
venv/bin/pip install cocotb==2.1.0 pytest==8.4.2 yowasp-yosys==0.72.0.0.post1310 yices-solver==2.6.5.post24
for t in yosys yosys-smtbmc yosys-witness; do printf '#!/bin/sh\nexec %s/venv/bin/yowasp-%s "$@"\n' "$T" $t > yw/$t; done
printf '#!/bin/sh\nPATH=%s/yw:$PATH exec %s/venv/bin/yowasp-sby "$@"\n' "$T" "$T" > yw/sby
cat > yw/yosys-abc <<'ABC'
#!/bin/bash
# Ubuntu's ABC predates pdr's -l switch (progress output only): drop it.
args=(); for a in "$@"; do args+=("${a//pdr -v -l/pdr -v}"); done
exec /usr/bin/yosys-abc "${args[@]}"
ABC
chmod +x yw/*

# the parts of IHP's process kit that timing needs
git clone --filter=blob:none --sparse https://github.com/IHP-GmbH/IHP-Open-PDK ihppdk
git -C ihppdk checkout a1101c1
git -C ihppdk sparse-checkout set ihp-sg13cmos5l/libs.ref/sg13cmos5l_stdcell/lib \
    ihp-sg13cmos5l/libs.ref/sg13cmos5l_stdcell/verilog ihp-sg13cmos5l/libs.ref/sg13cmos5l_io/verilog \
    ihp-sg13g2/libs.ref/sg13g2_sram/lib ihp-sg13g2/libs.ref/sg13g2_sram/lef

# timing analysis
git clone https://github.com/cuddorg/cudd && (cd cudd && git checkout f54f533 && autoreconf -fi && ./configure --prefix="$T/cudd-install" && make -j"$(nproc)" install)
git clone https://github.com/parallaxsw/OpenSTA && (cd OpenSTA && git checkout 9cdfcb9 && cmake -B build -DCUDD_DIR="$T/cudd-install" -DCMAKE_BUILD_TYPE=Release && cmake --build build -j"$(nproc)" --target sta)
cp "$(find OpenSTA -name sta -type f -perm -u+x | head -1)" bin/

cat > env.sh <<ENV
export PATH="$T/bin:$T/yw:\$PATH" IHP_PDK="$T/ihppdk"
. "$T/venv/bin/activate"
ENV
echo "Done. Now: source $T/env.sh"
