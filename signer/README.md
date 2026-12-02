# signer — URLs firmadas para subir fotos y audios

Servicio mínimo que devuelve una URL de subida a Cloud Storage válida 10 minutos.
La app nunca tiene credenciales de GCP.

```
POST {"filename": "foto.jpg", "contentType": "image/jpeg", "size": 123456}
→    {"uploadUrl": "https://storage.googleapis.com/...&X-Goog-Signature=...", "publicUrl": "https://storage.googleapis.com/<bucket>/uploads/..."}
```

Restricciones: solo imágenes (`jpeg`, `png`, `webp`) y audio; tamaño máximo `MAX_BYTES` (10 MB por defecto);
objetos bajo `uploads/AAAAMMDD/`.

## Desplegar (capa gratuita de Cloud Run)

```bash
PROJECT=<tu-proyecto>
BUCKET=<tu-bucket>          # en us-central1, us-east1 o us-west1 para la capa gratuita
SA=fire-signer@$PROJECT.iam.gserviceaccount.com

gcloud iam service-accounts create fire-signer --project $PROJECT
gcloud storage buckets add-iam-policy-binding gs://$BUCKET --member serviceAccount:$SA --role roles/storage.objectCreator
gcloud iam service-accounts add-iam-policy-binding $SA --member serviceAccount:$SA --role roles/iam.serviceAccountTokenCreator --project $PROJECT

gcloud run deploy fire-signer --source . --function sign_upload --base-image python312 \
  --region us-central1 --project $PROJECT --service-account $SA \
  --allow-unauthenticated --max-instances 1 \
  --set-env-vars BUCKET=$BUCKET,ALLOWED_ORIGINS=https://<tu-app>.web.app
```

El bucket necesita CORS para el `PUT` desde la versión web (`cors.json` en esta carpeta):

```bash
gcloud storage buckets update gs://$BUCKET --cors-file=cors.json
```

Para que `publicUrl` sea visible, da `roles/storage.objectViewer` a `allUsers` en el bucket,
o cambia el servicio para devolver también una URL firmada de lectura.
