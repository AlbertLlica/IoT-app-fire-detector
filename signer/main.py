"""Firma URLs de subida a Cloud Storage para la app Fire Detector.

Cloud Run (o Cloud Functions 2.ª gen.) con la cuenta de servicio del runtime:
no hay archivos de clave. La cuenta necesita en el bucket el rol
`roles/storage.objectCreator` y, sobre sí misma, `roles/iam.serviceAccountTokenCreator`
(para firmar con IAM signBlob).
"""
import datetime
import os
import re
import uuid

import functions_framework
import google.auth
from google.auth.transport import requests as gauth_requests
from google.cloud import storage

BUCKET = os.environ["BUCKET"]
ALLOWED_ORIGINS = [o.strip() for o in os.environ.get("ALLOWED_ORIGINS", "*").split(",")]
MAX_BYTES = int(os.environ.get("MAX_BYTES", str(10 * 1024 * 1024)))
ALLOWED_TYPES = re.compile(r"^(image/(jpeg|png|webp)|audio/(mpeg|mp4|aac|wav|webm|ogg|x-m4a|m4a))$")

_client = storage.Client()
_credentials, _ = google.auth.default()


def _cors(request):
    origin = request.headers.get("Origin", "")
    allow = "*" if "*" in ALLOWED_ORIGINS else (origin if origin in ALLOWED_ORIGINS else "")
    return {
        "Access-Control-Allow-Origin": allow,
        "Access-Control-Allow-Methods": "POST, OPTIONS",
        "Access-Control-Allow-Headers": "Content-Type",
        "Access-Control-Max-Age": "3600",
    }


@functions_framework.http
def sign_upload(request):
    headers = _cors(request)
    if request.method == "OPTIONS":
        return "", 204, headers
    if request.method != "POST":
        return {"error": "Usa POST"}, 405, headers

    body = request.get_json(silent=True) or {}
    content_type = str(body.get("contentType", ""))
    size = int(body.get("size") or 0)
    if not ALLOWED_TYPES.match(content_type):
        return {"error": f"Tipo no permitido: {content_type}"}, 400, headers
    if size <= 0 or size > MAX_BYTES:
        return {"error": f"Tamaño fuera de rango (máx. {MAX_BYTES} bytes)"}, 400, headers

    base = re.sub(r"[^A-Za-z0-9._-]", "_", str(body.get("filename", "archivo")))[-80:]
    name = f"uploads/{datetime.datetime.utcnow():%Y%m%d}/{uuid.uuid4().hex[:12]}_{base}"
    blob = _client.bucket(BUCKET).blob(name)

    _credentials.refresh(gauth_requests.Request())
    upload_url = blob.generate_signed_url(
        version="v4",
        expiration=datetime.timedelta(minutes=10),
        method="PUT",
        content_type=content_type,
        service_account_email=_credentials.service_account_email,
        access_token=_credentials.token,
    )
    return {
        "uploadUrl": upload_url,
        "publicUrl": f"https://storage.googleapis.com/{BUCKET}/{name}",
        "object": name,
    }, 200, headers
