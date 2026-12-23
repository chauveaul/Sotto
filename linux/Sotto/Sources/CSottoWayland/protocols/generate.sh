#!/usr/bin/env bash
# Regenerates the Wayland client code from the XML files in this folder.
# Needed only after changing an XML file; the results are committed.
set -euo pipefail
cd "$(dirname "$0")"
for xml in *.xml; do
  name="${xml%.xml}"
  wayland-scanner client-header "$xml" "$name.h"
  wayland-scanner private-code "$xml" "$name.c"
done
