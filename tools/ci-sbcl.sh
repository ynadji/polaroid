#!/bin/sh
# An SBCL for continuous integration, built from source.
#
#   ci-sbcl.sh resolve latest|master   print what that is now: the number of
#                                      the newest release, or master@COMMIT
#   ci-sbcl.sh build VERSION PREFIX    build VERSION and install it in PREFIX
#
# VERSION is a release, 2.6.7, or master@COMMIT.  Building needs an SBCL to
# build with on the path, and zstd's headers, for images that compress.
set -eu

REPO=https://github.com/sbcl/sbcl

latest() {
    git ls-remote --tags --refs "$REPO" 'sbcl-*' | sed 's|.*refs/tags/sbcl-||' |
        grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -t. -k1,1n -k2,2n -k3,3n | tail -1
}

case "${1:-}" in
resolve)
    case "$2" in
    latest) latest ;;
    master) echo "master@$(git ls-remote "$REPO" refs/heads/master | cut -f1)" ;;
    *) echo "$2" ;;
    esac
    ;;
build)
    version=$2
    prefix=$3
    work=$(mktemp -d)
    mkdir "$work/sbcl"
    cd "$work/sbcl"
    case "$version" in
    master@*)
        commit=${version#master@}
        git init -q .
        git fetch -q --depth 1 "$REPO" "$commit"
        git checkout -q FETCH_HEAD
        # A shallow clone has no tags to describe itself by.
        rm -rf .git
        echo "\"$(latest).master.$(echo "$commit" | cut -c1-8)\"" > version.lisp-expr
        ;;
    *)
        curl -fsSL "$REPO/archive/refs/tags/sbcl-$version.tar.gz" | tar -xz --strip-components 1
        echo "\"$version\"" > version.lisp-expr
        ;;
    esac
    if [ "$(uname)" = Darwin ] && command -v brew > /dev/null; then
        # Where Homebrew keeps zstd.
        CPATH="$(brew --prefix)/include${CPATH:+:$CPATH}"
        LIBRARY_PATH="$(brew --prefix)/lib${LIBRARY_PATH:+:$LIBRARY_PATH}"
        export CPATH LIBRARY_PATH
    fi
    if ! sh make.sh --fancy --prefix="$prefix" > "$work/make.log" 2>&1; then
        tail -60 "$work/make.log"
        exit 1
    fi
    sh install.sh > "$work/install.log" 2>&1
    "$prefix/bin/sbcl" --version
    ;;
*)
    sed -n '2,9p' "$0"
    exit 2
    ;;
esac
