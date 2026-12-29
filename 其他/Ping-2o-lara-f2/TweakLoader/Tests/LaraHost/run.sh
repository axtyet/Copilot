#!/bin/sh
# Compile the same host and native resource path as lara, without loading the app.
set -eu
cd "$(dirname "$0")/../../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp TweakLoader/Sources/TweakCore/Resources/* "$work/"
xcrun swiftc -emit-module -emit-library -static -module-name TweakCore \
    -emit-module-path "$work/TweakCore.swiftmodule" -o "$work/libTweakCore.a" \
    TweakLoader/Sources/TweakCore/*.swift
xcrun swiftc -I "$work" -L "$work" -lTweakCore -o "$work/HostTests" \
    lara/classes/tweaks/TweakLoader/LaraTweakHost.swift TweakLoader/Tests/LaraHost/HostTests.swift
"$work/HostTests"
xcrun clang -fobjc-arc -Wall -Wextra -Werror -framework Foundation -framework QuartzCore \
    -framework CoreGraphics -framework ImageIO -o "$work/PluginTests" \
    TweakLoader/Tests/LaraHost/PluginTests.m tweaks/Snow/TweakMain.m tweaks/IconBounce/TweakMain.m tweaks/Cylinder/TweakMain.m
"$work/PluginTests"
xcrun swiftc -o "$work/SceneResumeTests" lara/classes/SceneResume.swift \
    TweakLoader/Tests/LaraHost/SceneResumeTests.swift
"$work/SceneResumeTests"
