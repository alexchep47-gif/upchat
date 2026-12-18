#!/usr/bin/env bash
# Builds the official MeshCore companion_radio firmware as a Linux program
# (tool/meshcore_lab/build/meshcore_node). Sources are fetched at pinned
# versions; nothing in the firmware is modified.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
out="$here/build"
src="$out/src"
MESHCORE_TAG="${MESHCORE_TAG:-companion-v1.19.0}"
CRYPTO_COMMIT="37a76b8f7516568e1c575b6dc9268da1ccaac6b6"   # rweather/arduinolibs
BASE64_TAG="1.3.0"                                         # Densaugeo/base64_arduino

mkdir -p "$src"
if [ ! -d "$src/MeshCore" ]; then
  git clone -q --depth 1 --branch "$MESHCORE_TAG" https://github.com/meshcore-dev/MeshCore.git "$src/MeshCore"
fi
if [ ! -d "$src/arduinolibs" ]; then
  git clone -q https://github.com/rweather/arduinolibs.git "$src/arduinolibs"
  git -C "$src/arduinolibs" checkout -q "$CRYPTO_COMMIT"
fi
if [ ! -d "$src/base64" ]; then
  git clone -q --depth 1 --branch "$BASE64_TAG" https://github.com/Densaugeo/base64_arduino.git "$src/base64"
fi

mc="$src/MeshCore"
crypto="$src/arduinolibs/libraries/Crypto"
ex="$mc/examples/companion_radio"
obj="$out/obj${MESHCORE_DEBUG:+-debug}"
mkdir -p "$obj"

CXX="${CXX:-g++}"
CC="${CC:-gcc}"
defs=(${MESHCORE_DEBUG:+-DMESH_DEBUG=1 -DMESH_PACKET_LOGGING=1 -DBRIDGE_DEBUG=1} -DARDUINO=100 -DESP32=1 -DNDEBUG -DMAX_CONTACTS=350 -DMAX_GROUP_CHANNELS=40 -DOFFLINE_QUEUE_SIZE=256)
incs=(-I"$here/shim" -I"$mc/src" -I"$mc/src/helpers" -I"$mc/lib/ed25519" -I"$crypto" -I"$src/base64/src" -I"$ex")
flags=(-O2 -g0 ${MESHCORE_DEBUG:+-g -O0} -w -fno-exceptions)

sources=(
  "$mc/src/Dispatcher.cpp" "$mc/src/Identity.cpp" "$mc/src/Mesh.cpp" "$mc/src/Packet.cpp" "$mc/src/Utils.cpp"
  "$mc/src/helpers/BaseChatMesh.cpp" "$mc/src/helpers/IdentityStore.cpp" "$mc/src/helpers/StaticPoolPacketManager.cpp"
  "$mc/src/helpers/AdvertDataHelpers.cpp" "$mc/src/helpers/TxtDataHelpers.cpp" "$mc/src/helpers/TransportKeyStore.cpp"
  "$mc/src/helpers/RegionMap.cpp" "$mc/src/helpers/ArduinoSerialInterface.cpp" "$mc/src/helpers/ClientACL.cpp"
  "$mc/src/helpers/CommonGpsPrefs.cpp" "$mc/src/helpers/CommonRadioPrefs.cpp" "$mc/src/helpers/ConfigSerializer.cpp"
  "$mc/src/helpers/DynamicConfigSerializer.cpp"
  "$ex/MyMesh.cpp" "$ex/DataStore.cpp"
  "$here/host.cpp"
)
# rweather Crypto, built the way the library builds itself on a host.
cryptosources=(AES128 AESCommon BlockCipher Crypto Hash SHA256 SHA512 Ed25519 Curve25519 BigNumberUtil RNG NoiseSource ChaCha Cipher)
csources=()
for f in fe ge sc sha512 verify keypair sign seed add_scalar key_exchange; do csources+=("$mc/lib/ed25519/$f.c"); done

objs=()
for f in "${sources[@]}"; do
  o="$obj/$(echo "$f" | sed "s#$src/##;s#$here/##;s#[/.]#_#g").o"
  [ -f "$o" ] && [ "$o" -nt "$f" ] && [ "$o" -nt "$here/shim/target.h" ] || $CXX -std=gnu++17 "${flags[@]}" "${defs[@]}" "${incs[@]}" -c "$f" -o "$o"
  objs+=("$o")
done
for f in "${cryptosources[@]}"; do
  o="$obj/crypto_$f.o"
  [ -f "$o" ] || $CXX -std=gnu++17 -O2 -w -DHOST_BUILD -I"$here/shim" -I"$crypto" -c "$crypto/$f.cpp" -o "$o"
  objs+=("$o")
done
for f in "${csources[@]}"; do
  o="$obj/$(basename "$f" .c)_c.o"
  [ -f "$o" ] || $CC -O2 -w -I"$mc/lib/ed25519" -c "$f" -o "$o"
  objs+=("$o")
done
$CXX "${objs[@]}" -o "$out/meshcore_node${MESHCORE_DEBUG:+-debug}"
echo "built $out/meshcore_node (MeshCore $MESHCORE_TAG)"
