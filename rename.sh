#!/bin/bash

for f in *.bat; do
    [ -e "$f" ] || continue
    mv -- "$f" "${f// /_}"
done
