#!/usr/bin/env bash
# Validate Automas API manifest.json coverage against the repository tree.
# Usage: bash scripts/validate-manifest.sh [REPO_ROOT]
set -euo pipefail

ROOT="$(cd "${1:-$(dirname "$0")/..}" && pwd)"
MANIFEST="${ROOT}/manifest.json"

[[ -f "$MANIFEST" ]] || { echo "ERROR: missing $MANIFEST" >&2; exit 1; }
command -v php >/dev/null || { echo "ERROR: php required" >&2; exit 1; }

php -r '
$root = rtrim($argv[1], "/\\");
$manifestPath = $root . "/manifest.json";
$m = json_decode(file_get_contents($manifestPath), true);
if (!is_array($m)) {
    fwrite(STDERR, "ERROR: invalid JSON in manifest.json\n");
    exit(1);
}
$required = array("product", "package_name", "version_file", "install_copy", "directories");
foreach ($required as $k) {
    if (!isset($m[$k])) {
        fwrite(STDERR, "ERROR: manifest missing key: $k\n");
        exit(1);
    }
}
$missing = array();
$optionalMissing = array();
foreach ($m["install_copy"] as $entry) {
    if (!isset($entry["src"])) {
        fwrite(STDERR, "ERROR: install_copy entry missing src\n");
        exit(1);
    }
    $src = str_replace("\\", "/", $entry["src"]);
    if ($src === "" || strpos($src, "..") !== false || (isset($src[0]) && ($src[0] === "/" || preg_match("#^[A-Za-z]:#", $src)))) {
        fwrite(STDERR, "ERROR: unsafe install_copy src: $src\n");
        exit(1);
    }
    $path = $root . "/" . $src;
    $optional = !empty($entry["optional"]);
    $exists = is_file($path) || is_dir($path);
    if (!$exists) {
        if ($optional) {
            $optionalMissing[] = $src;
        } else {
            $missing[] = $src;
        }
    }
}
$pkg = isset($m["package_files"]) && is_array($m["package_files"]) ? $m["package_files"] : array();
foreach ($pkg as $rel) {
    $rel = str_replace("\\", "/", (string)$rel);
    if ($rel === "" || strpos($rel, "..") !== false) {
        fwrite(STDERR, "ERROR: unsafe package_files entry: $rel\n");
        exit(1);
    }
    $path = $root . "/" . $rel;
    if (!is_file($path) && !is_dir($path)) {
        $missing[] = $rel . " (package_files)";
    }
}
if ($missing) {
    fwrite(STDERR, "ERROR: missing required paths:\n  - " . implode("\n  - ", $missing) . "\n");
    exit(1);
}
echo "MANIFEST_OK\n";
echo "install_copy=" . count($m["install_copy"]) . "\n";
echo "package_files=" . count($pkg) . "\n";
if ($optionalMissing) {
    echo "optional_absent=" . implode(",", $optionalMissing) . "\n";
}
' "$ROOT"
