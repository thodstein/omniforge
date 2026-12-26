#!/usr/bin/env bash
# ==============================================================================
# OmniForge: подготовка ONNX-моделей PP-OCRv4 и ассетов для сборки Android
# ==============================================================================
set -euo pipefail

FORCE=false
UPDATE_LOCK=false
REUSE_LOCAL=false
WITH_OPENCV=false
WITH_WHISPER=false

for arg in "$@"; do
  case $arg in
    --force) FORCE=true ;;
    --update-lock) UPDATE_LOCK=true ;;
    --reuse-local) REUSE_LOCAL=true ;;
    --with-opencv) WITH_OPENCV=true ;;
    --with-whisper) WITH_WHISPER=true ;;
    *) echo "Неизвестный аргумент: $arg" >&2 ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
ASSETS_DIR="${ROOT_DIR}/android/app/src/main/assets/models"
LOCAL_MODELS_DIR="${ROOT_DIR}/models"
CHECKSUM_FILE="${ASSETS_DIR}/models.sha256"
MANIFEST_FILE="${ASSETS_DIR}/manifest.json"

CLR_CYAN='\033[0;36m'; CLR_GREEN='\033[0;32m'; CLR_YELLOW='\033[1;33m'; CLR_RED='\033[0;31m'; CLR_RESET='\033[0m'
log_step() { echo -e "${CLR_CYAN}[STEP] $1${CLR_RESET}"; }
log_ok()   { echo -e "  ${CLR_GREEN}[OK] $1${CLR_RESET}"; }
log_warn() { echo -e "  ${CLR_YELLOW}[WARN] $1${CLR_RESET}"; }
log_err()  { echo -e "  ${CLR_RED}[ERR] $1${CLR_RESET}"; }

if [ "$REUSE_LOCAL" = false ]; then
  if ! command -v curl &> /dev/null; then
    log_err "Требуемая утилита 'curl' не найдена в PATH."
    exit 1
  fi
fi
if [ "$WITH_OPENCV" = true ] && ! command -v unzip &> /dev/null; then
  log_err "Для --with-opencv требуется утилита 'unzip' в PATH."
  exit 1
fi

if command -v sha256sum &> /dev/null; then
  SHA_CMD="sha256sum"
elif command -v shasum &> /dev/null; then
  SHA_CMD="shasum -a 256"
else
  log_err "Не найдена утилита подсчёта SHA-256 (sha256sum или shasum)."
  exit 1
fi

mkdir -p "${ASSETS_DIR}"
log_step "Подготовка ONNX-моделей PP-OCRv4 для Android ассетов"

# Имена файлов соответствуют scripts/engines.lock.json и models/ (Windows).
MODELS=(
  "ch_PP-OCRv4_det_infer.onnx|https://huggingface.co/SWHL/RapidOCR/resolve/main/PP-OCRv4/ch_PP-OCRv4_det_infer.onnx|https://hf-mirror.com/SWHL/RapidOCR/resolve/main/PP-OCRv4/ch_PP-OCRv4_det_infer.onnx"
  "ch_ppocr_mobile_v2.0_cls_infer.onnx|https://huggingface.co/SWHL/RapidOCR/resolve/main/PP-OCRv1/ch_ppocr_mobile_v2.0_cls_infer.onnx|https://hf-mirror.com/SWHL/RapidOCR/resolve/main/PP-OCRv1/ch_ppocr_mobile_v2.0_cls_infer.onnx"
  "cyrillic_PP-OCRv3_rec_infer.onnx|https://huggingface.co/ml-resources/RapidOCR/resolve/main/onnx/PP-OCRv4/rec/cyrillic_PP-OCRv3_rec_mobile.onnx|https://huggingface.co/ml-resources/RapidOCR/resolve/main/onnx/PP-OCRv4/rec/cyrillic_PP-OCRv3_rec_mobile.onnx"
  "en_PP-OCRv4_rec_infer.onnx|https://huggingface.co/ml-resources/RapidOCR/resolve/main/onnx/PP-OCRv4/rec/en_PP-OCRv4_rec_mobile.onnx|https://huggingface.co/ml-resources/RapidOCR/resolve/main/onnx/PP-OCRv4/rec/en_PP-OCRv4_rec_mobile.onnx"
  "slanet_plus.onnx|https://huggingface.co/opticsWolf/slanet-plus-onnx/resolve/main/slanet-plus.onnx|https://huggingface.co/opticsWolf/slanet-plus-onnx/resolve/main/slanet-plus.onnx"
  "cyrillic_dict.txt|https://huggingface.co/ml-resources/RapidOCR/resolve/main/paddle/PP-OCRv4/rec/cyrillic_PP-OCRv3_rec_mobile/cyrillic_dict.txt|https://huggingface.co/ml-resources/RapidOCR/resolve/main/paddle/PP-OCRv4/rec/cyrillic_PP-OCRv3_rec_mobile/cyrillic_dict.txt"
  "en_dict.txt|https://huggingface.co/ml-resources/RapidOCR/resolve/main/paddle/PP-OCRv4/rec/en_PP-OCRv4_rec_mobile/en_dict.txt|https://huggingface.co/ml-resources/RapidOCR/resolve/main/paddle/PP-OCRv4/rec/en_PP-OCRv4_rec_mobile/en_dict.txt"
  "ppocr_keys_v1.txt|https://huggingface.co/ph99/rapidocr-ppocrv4-mobile/resolve/main/ppocr_keys_v1.txt|https://raw.githubusercontent.com/RapidAI/RapidOCR/main/python/rapidocr_paddle/models/ppocr_keys_v1.txt"
)

download_with_fallback() {
  local dest="$1"; local primary="$2"; local fallback="$3"
  if curl -fL --retry 2 --retry-delay 2 -s -S "$primary" -o "$dest"; then
    return 0
  fi
  log_warn "Основной источник недоступен, пробуем зеркало..."
  curl -fL --retry 2 --retry-delay 2 -s -S "$fallback" -o "$dest"
}

missing=0
for spec in "${MODELS[@]}"; do
  IFS="|" read -r filename primary fallback <<< "$spec"
  dest="${ASSETS_DIR}/${filename}"
  local_src="${LOCAL_MODELS_DIR}/${filename}"

  if [ -f "$dest" ] && [ "$FORCE" = false ]; then
    log_ok "Файл уже присутствует: ${filename}"
    continue
  fi

  if [ "$REUSE_LOCAL" = true ] && [ -f "$local_src" ]; then
    log_ok "Копирование из локального каталога models/: ${filename}"
    cp -f "$local_src" "$dest"
  else
    log_ok "Загрузка: ${filename} ..."
    if ! download_with_fallback "$dest" "$primary" "$fallback"; then
      log_warn "Не удалось загрузить ${filename} — файл будет пропущен (модель может отсутствовать в locks-манифесте)."
      rm -f "$dest"
      missing=$((missing + 1))
    fi
  fi
done

log_step "Верификация целостности артефактов"
if [ "$UPDATE_LOCK" = true ] || [ ! -f "$CHECKSUM_FILE" ]; then
  (cd "${ASSETS_DIR}" && $SHA_CMD *.onnx *.txt > "models.sha256" 2>/dev/null || true)
  log_ok "Контрольный файл SHA-256 сформирован: ${CHECKSUM_FILE}"
else
  (cd "${ASSETS_DIR}" && $SHA_CMD -c "models.sha256")
  log_ok "Все контрольные суммы совпадают."
fi

log_step "Генерация runtime manifest.json"
cat > "${MANIFEST_FILE}" << 'EOF'
{
  "manifest_version": "1.0.0",
  "pipeline_name": "PP-OCRv4-OmniForge",
  "detection": { "model": "ch_PP-OCRv4_det_infer.onnx", "description": "Text detection backbone (DBNet)" },
  "classifier": { "model": "ch_ppocr_mobile_v2.0_cls_infer.onnx", "description": "Orientation classification (0/180)" },
  "languages": [
    { "code": "cyrillic", "model": "cyrillic_PP-OCRv3_rec_infer.onnx", "dictionary": "cyrillic_dict.txt", "label": "Russian / Cyrillic" },
    { "code": "en", "model": "en_PP-OCRv4_rec_infer.onnx", "dictionary": "en_dict.txt", "label": "English / Latin" }
  ],
  "table_structure": { "model": "slanet_plus.onnx", "description": "Table layout recognition (SLANet+)" }
}
EOF
log_ok "Файл manifest.json сформирован."

if [ "$missing" -gt 0 ]; then
  log_warn "Не загружено моделей: ${missing}. Проверьте доступность источников (VPN/прокси) и повторите с --force."
fi

TOTAL_SIZE_KB=$(du -sk "${ASSETS_DIR}" | cut -f1)
TOTAL_SIZE_MB=$((TOTAL_SIZE_KB / 1024))
echo "  Общий вес моделей в assets: ${TOTAL_SIZE_MB} МБ"

if [ "$WITH_OPENCV" = true ]; then
  log_step "Загрузка OpenCV Android SDK"
  OPENCV_DIR="${ROOT_DIR}/android/sdk/opencv"
  if [ ! -d "$OPENCV_DIR" ]; then
    mkdir -p "${OPENCV_DIR}"
    OPENCV_URL="https://github.com/opencv/opencv/releases/download/4.9.0/opencv-4.9.0-android-sdk.zip"
    TMP_CV="${ROOT_DIR}/temp_opencv.zip"
    log_ok "Скачивание OpenCV 4.9.0 Android SDK..."
    curl -fL --retry 3 -s -S "$OPENCV_URL" -o "$TMP_CV"
    unzip -q "$TMP_CV" -d "${ROOT_DIR}/temp_cv_unzip"
    cp -r "${ROOT_DIR}/temp_cv_unzip/OpenCV-android-sdk/sdk/"* "${OPENCV_DIR}/"
    rm -rf "$TMP_CV" "${ROOT_DIR}/temp_cv_unzip"
    log_ok "OpenCV SDK распакован в android/sdk/opencv"
  else
    log_ok "OpenCV SDK уже присутствует в проекте."
  fi
fi

if [ "$WITH_WHISPER" = true ]; then
  log_step "Опциональная подготовка модели Whisper (ggml-small-q5_1.bin)"
  ANDROID_WHISPER_DIR="${ASSETS_DIR}/whisper"
  mkdir -p "${ANDROID_WHISPER_DIR}"
  WHISPER_MODEL_NAME="ggml-small-q5_1.bin"
  WHISPER_DEST="${ANDROID_WHISPER_DIR}/${WHISPER_MODEL_NAME}"
  LOCAL_WHISPER_SRC="${LOCAL_MODELS_DIR}/whisper/${WHISPER_MODEL_NAME}"
  if [ -f "$WHISPER_DEST" ] && [ "$FORCE" = false ]; then
    log_ok "Модель Whisper уже присутствует в assets."
  elif [ "$REUSE_LOCAL" = true ] && [ -f "$LOCAL_WHISPER_SRC" ]; then
    cp -f "$LOCAL_WHISPER_SRC" "$WHISPER_DEST"
    log_ok "Скопирована модель Whisper из models/whisper."
  else
    log_ok "Скачивание модели Whisper (~190 МБ) с HuggingFace / hf-mirror..."
    if ! curl -fL --retry 2 --retry-delay 2 -s -S "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/${WHISPER_MODEL_NAME}" -o "$WHISPER_DEST"; then
      curl -fL --retry 2 --retry-delay 2 -s -S "https://hf-mirror.com/ggerganov/whisper.cpp/resolve/main/${WHISPER_MODEL_NAME}" -o "$WHISPER_DEST"
    fi
  fi
  if [ "$UPDATE_LOCK" = true ]; then
    (cd "${ANDROID_WHISPER_DIR}" && $SHA_CMD "${WHISPER_MODEL_NAME}" > "${WHISPER_MODEL_NAME}.sha256")
  fi
fi

log_ok "Подготовка Android-компонентов завершена."
