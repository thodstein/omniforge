#!/usr/bin/env bash
# OmniForge: загрузка исходников проектов-доноров в ./donors/ (Linux/macOS/Git Bash).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
DONORS_DIR="${ROOT_DIR}/donors"
GITIGNORE_FILE="${ROOT_DIR}/.gitignore"

mkdir -p "${DONORS_DIR}"

# Защита от попадания доноров в коммиты основного репозитория
if [ -f "${GITIGNORE_FILE}" ]; then
  if ! grep -q "^donors/" "${GITIGNORE_FILE}"; then
    printf "\ndonors/\n" >> "${GITIGNORE_FILE}"
    echo "[INFO] donors/ добавлен в .gitignore"
  fi
else
  echo "donors/" > "${GITIGNORE_FILE}"
fi

REPOS=(
  "ImageToolbox:T8RIN/ImageToolbox"
  "Stirling-PDF:Stirling-Tools/Stirling-PDF"
  "Umi-OCR:hiroi-sora/Umi-OCR"
  "OneBox:wangzhishou/OneBox"
  "Thumbwright:DailenG/Thumbwright"
  "FileConverter:Tichau/FileConverter"
  "SnapOtter:snapotter-hq/SnapOtter"
  "VERT:VERT-sh/VERT"
  "ConvertX:C4illin/ConvertX"
)

failed=0
for entry in "${REPOS[@]}"; do
  IFS=":" read -r name repo <<< "$entry"
  target="${DONORS_DIR}/${name}"
  echo "=== Загрузка $repo -> donors/$name ==="
  if [ -d "${target}/.git" ]; then
    git -C "$target" pull --ff-only || failed=$((failed + 1))
  else
    rm -rf "$target"
    git clone --depth 1 --single-branch "https://github.com/${repo}.git" "$target" || failed=$((failed + 1))
  fi
done

if [ "$failed" -ne 0 ]; then
  echo "Не удалось загрузить доноров: ${failed}" >&2
  exit 1
fi
echo "Все проекты-доноры успешно загружены в ${DONORS_DIR}."
