#!/bin/bash
# Jibri finalize script — called after recording finishes
# Uploads recording to MinIO and notifies meet-admin API
# Docs: https://github.com/jitsi/jibri#finalize-script

RECORDING_DIR="$1"
STATUS="$2"

echo "[jibri-finalize] Recording dir: $RECORDING_DIR, status: $STATUS"

if [ "$STATUS" != "SUCCESS" ]; then
  echo "[jibri-finalize] Recording failed, skipping upload"
  exit 0
fi

# Find the mp4 file
RECORDING_FILE=$(find "$RECORDING_DIR" -name "*.mp4" | head -1)
if [ -z "$RECORDING_FILE" ]; then
  echo "[jibri-finalize] No .mp4 found in $RECORDING_DIR"
  exit 0
fi

FILE_NAME=$(basename "$RECORDING_FILE")
FILE_SIZE=$(stat -c%s "$RECORDING_FILE" 2>/dev/null || stat -f%z "$RECORDING_FILE")
ROOM_UID=$(basename "$RECORDING_DIR")
FILE_KEY="jibri-recordings/${ROOM_UID}/${FILE_NAME}"

echo "[jibri-finalize] Uploading $FILE_NAME ($FILE_SIZE bytes) → MinIO key: $FILE_KEY"

# Upload to MinIO using mc (minio client)
mc alias set minio "${S3_ENDPOINT:-http://minio:9000}" "${S3_ACCESS_KEY:-minioadmin}" "${S3_SECRET_KEY:-minioadmin}" --quiet 2>/dev/null
mc cp "$RECORDING_FILE" "minio/${S3_BUCKET:-meet-admin}/$FILE_KEY"
UPLOAD_EXIT=$?

if [ $UPLOAD_EXIT -ne 0 ]; then
  echo "[jibri-finalize] MinIO upload failed (exit $UPLOAD_EXIT)"
  exit 1
fi

echo "[jibri-finalize] Upload successful. Notifying API..."

# Notify meet-admin API so the recording appears in the DB
API_URL="${API_INTERNAL_URL:-http://api:3000/api/v1}"
SECRET="${JIBRI_WEBHOOK_SECRET:-changeme}"

# Look up room by uid
ROOM_ID=$(curl -sf "$API_URL/recordings-internal/lookup-room?uid=$ROOM_UID" \
  -H "X-Internal-Secret: $SECRET" 2>/dev/null | python3 -c "import sys,json; print(json.load(sys.stdin).get('id',''))" 2>/dev/null)

if [ -n "$ROOM_ID" ]; then
  curl -sf -X POST "$API_URL/recordings-internal/webhook/$ROOM_ID" \
    -H "Content-Type: application/json" \
    -d "{\"secret\":\"$SECRET\",\"fileKey\":\"$FILE_KEY\",\"fileName\":\"$FILE_NAME\",\"fileSize\":$FILE_SIZE}" \
    && echo "[jibri-finalize] API notified for room $ROOM_ID" \
    || echo "[jibri-finalize] API notify failed (non-critical)"
else
  echo "[jibri-finalize] Could not resolve room ID for uid=$ROOM_UID — recording saved to MinIO but not in DB"
fi

exit 0
