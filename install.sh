#!/usr/bin/env bash
# Installs Lia outside the checkout (until it is in the Julia registry).
#   ./install.sh [--prefix DIR] [--repo URL_OR_PATH] [--ref REF] [--uninstall]
# Clones the repository into PREFIX/share/lia, instantiates the dependencies and links
# PREFIX/bin/lia. Idempotent: running it again updates the installation.
# Equivalent variables: LIA_PREFIX, LIA_REPO, LIA_REF, LIA_MIN_JULIA.
set -euo pipefail

# An inherited Julia environment (e.g. from Pkg.test) must not leak into the child julia.
unset JULIA_PROJECT JULIA_LOAD_PATH

prefix="${LIA_PREFIX:-$HOME/.local}"
repo="${LIA_REPO:-https://github.com/morazotti/lia.jl.git}"
ref="${LIA_REF:-}"
min_julia="${LIA_MIN_JULIA:-1.10}"
uninstall=0

die() { echo "install.sh: $*" >&2; exit 1; }

while [ $# -gt 0 ]; do
  case "$1" in
    --prefix) [ $# -ge 2 ] || die "--prefix needs a value"; prefix="$2"; shift 2 ;;
    --repo) [ $# -ge 2 ] || die "--repo needs a value"; repo="$2"; shift 2 ;;
    --ref) [ $# -ge 2 ] || die "--ref needs a value"; ref="$2"; shift 2 ;;
    --uninstall) uninstall=1; shift ;;
    -h|--help) sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
done

case "$prefix" in /*) ;; *) prefix="$PWD/$prefix" ;; esac
case "$repo" in
  */*) if [ -e "$repo" ]; then repo="$(cd "$repo" && pwd)"; fi ;;
esac
share="$prefix/share/lia"
link="$prefix/bin/lia"

if [ "$uninstall" = 1 ]; then
  if [ -L "$link" ] && [[ "$(readlink "$link")" == "$share/"* ]]; then
    rm "$link"
  elif [ -e "$link" ]; then
    echo "keeping $link (does not point to $share)" >&2
  fi
  rm -rf "$share"
  echo "Lia removed from $prefix"
  exit 0
fi

command -v julia >/dev/null 2>&1 || die "julia not found in PATH (https://julialang.org/downloads/)"
command -v git >/dev/null 2>&1 || die "git not found in PATH"

have="$(julia --startup-file=no -e 'print(VERSION.major, ".", VERSION.minor)')"
ok="$(julia --startup-file=no -e 'print(VERSION >= VersionNumber(ARGS[1]))' "$min_julia.0")"
[ "$ok" = true ] || die "Julia $have is too old (minimum $min_julia)"

if [ -d "$share/.git" ]; then
  git -C "$share" remote set-url origin "$repo"
  git -C "$share" fetch --quiet origin ${ref:-HEAD}
  git -C "$share" checkout --quiet --force --detach FETCH_HEAD
else
  [ ! -e "$share" ] || die "$share exists and is not a Lia installation"
  mkdir -p "$(dirname "$share")"
  git clone --quiet "$repo" "$share"
  [ -z "$ref" ] || git -C "$share" checkout --quiet --detach "$ref"
fi

julia --startup-file=no --project="$share" -e 'using Pkg; Pkg.instantiate(); Pkg.precompile()'

mkdir -p "$prefix/bin"
if [ -e "$link" ] && [ ! -L "$link" ]; then die "$link exists and is not a link"; fi
ln -sfn "$share/bin/lia" "$link"

echo "Lia installed in $share (command: $link)"
case ":$PATH:" in
  *":$prefix/bin:"*) ;;
  *) echo "Add $prefix/bin to PATH:  export PATH=\"$prefix/bin:\$PATH\"" ;;
esac
