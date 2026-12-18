#!/usr/bin/env bash
set -euo pipefail
ulimit -c 0
cd "$(dirname "$0")/../.."
android=${1:-../tulis}
storage=$android/app/src/main/java/io/github/fadhil_sabar/tulis/storage
cache=${GRADLE_USER_HOME:-$HOME/.gradle}
libs=("$cache"/wrapper/dists/gradle-*-bin/*/gradle-*/lib/kotlin-compiler-embeddable-*.jar)
lib=$(dirname "${libs[-1]}")
json=("$cache"/caches/modules-2/files-2.1/org.json/json/*/*/json-*.jar)
stdlib=("$lib"/kotlin-stdlib-*.jar)
if [[ ! -f "$storage/NotebookArchive.kt" || ! -f "${json[-1]}" || ! -f "${stdlib[0]}" ]]; then
    echo "Periksa path Tulis Android dan cache Gradle untuk Kotlin dan org.json." >&2
    exit 1
fi
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cp="${stdlib[0]}:${json[-1]}"
java -cp "$lib/*" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect \
    -classpath "$cp" -d "$tmp/android.jar" "$storage"/{ImageRefs,RawPage,NotebookArchive}.kt Tests/Interop/Android.kt
java -cp "$tmp/android.jar:$cp" AndroidKt "$tmp" pack
swiftc -swift-version 6 Sources/TulisCore/*.swift Tests/Interop/main.swift -o "$tmp/check"
"$tmp/check" "$tmp"
java -cp "$tmp/android.jar:$cp" AndroidKt "$tmp" verify
