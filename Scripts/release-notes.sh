#!/bin/bash
# Turns Release Please's changelog for one version (standard input) into the short notes that the
# release page and the update window show (standard output): without the version heading, which
# the release's title already says, without commit links, and with each entry capitalised.
#
#   gh release view v1.2.3 --json body --jq .body | Scripts/release-notes.sh
set -euo pipefail

perl -0777 -pe '
    s/^#{1,3} \[?\d+\.\d+\.\d+[^\n]*\n//mg;              # "## [1.2.3](compare link) (date)"
    s/ \(\[[0-9a-f]{7,40}\]\([^)\s]*\)\)//g;             # " ([abc1234](commit link))"
    s/^([*-] )([a-z])/$1\u$2/mg;                         # "* add x" -> "* Add x"
    s/\A\s+//; s/\s*\z/\n/;                              # no blank lines at the ends
'
