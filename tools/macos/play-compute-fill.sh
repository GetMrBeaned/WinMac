#!/bin/sh
# Series S workaround for black bands on newly visible walls.
# Keep the game's compute rays and use the ambient estimate as a lower
# bound on indirect diffuse light. Leave reflections and fog alone.
set -eu
export WINMAC_CONSOLE=series-s RAYS=compute
export WINMAC_AMBIENT=estimate:1.5 WINMAC_AMBIENT_FLOOR=0.35 WINMAC_AMBIENT_LEFT=10000
export WINMAC_AMBIENT_REFLECT=0 WINMAC_AMBIENT_REFLECT_FLOOR=0
export WINMAC_AMBIENT_AIR=0
exec "$(dirname "$0")/repro-native.sh" "$@"
