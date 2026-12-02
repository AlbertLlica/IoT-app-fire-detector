# Fire Detector – App IoT de detección de incendios

**Demo web:** https://fire-detector.albertllica.workers.dev (modo demo: pulsa "Simular alerta").

App Flutter (web/móvil) que:
- Escucha las alertas del sensor de fuego por MQTT (HiveMQ Cloud).
- Ante cada alerta captura automáticamente una foto y 3 s de audio como evidencia, los sube a Google Cloud Storage con URLs firmadas y publica el nombre de la foto en el tópico `pic`. Después espera 60 s antes de la siguiente captura.
- Permite tomar fotos y grabar audio a mano, escucharlo y subirlo.
- Muestra el estado de la conexión, un panel de alerta con cuenta atrás y un registro de eventos. La interfaz se adapta a móvil y escritorio.

Sin `MQTT_HOST` la app arranca en **modo demo** ("Simular alerta"), y sin `UPLOAD_SIGNER_URL` no sube nada a la nube.

## Requisitos
- Flutter 3.10+ y SDK de Android/iOS configurados.
- Acceso a internet.
- Archivo `lib/gcp.json` con credenciales de service account (ya incluido). **Nota**: Exponer llaves en el cliente no es seguro para producción; se recomienda backend o Signed URLs.

## Dependencias clave
- mqtt_client
- image_picker, record, audioplayers
- googleapis, googleapis_auth, mime, path

## Configuración HiveMQ
Las credenciales no van en el código: se pasan al compilar con `--dart-define`
(guárdalas en un archivo `dart_defines.json` fuera de git):
```json
{
  "MQTT_HOST": "<tu-host>.s1.eu.hivemq.cloud",
  "MQTT_USERNAME": "<usuario>",
  "MQTT_PASSWORD": "<clave>",
  "MQTT_CLIENT_ID": "fire-detector-app",
  "UPLOAD_SIGNER_URL": "https://fire-signer-xxxx.run.app"
}
```
Usa en HiveMQ un usuario con permisos solo sobre los tópicos de la app: en la versión web
las credenciales viajan al navegador.
- Web usa WebSocket seguro (wss://host:8884/mqtt) en `mqtt_client_factory_web.dart`.
- Móvil/escritorio usa TLS por puerto 8883 en `mqtt_client_factory_io.dart`. Si tu instancia requiere certificado propio o WS, ajusta aquí.

## Permisos (Android)
`android/app/src/main/AndroidManifest.xml` incluye:
- INTERNET
- CAMERA
- RECORD_AUDIO

## Ejecutar
```bash
flutter pub get
flutter run -d chrome  --dart-define-from-file=dart_defines.json   # web
flutter run -d android --dart-define-from-file=dart_defines.json   # Android
```

## Flujo en la app
1) Conectar y escuchar un tópico MQTT (o "Simular alerta" en modo demo).
2) Al llegar una alerta: foto + audio automáticos → subida a GCP → mensaje en `pic` → 60 s de espera.
3) Manual: "Tomar foto" / "Subir foto" y "Grabar" / "Escuchar" / "Subir".

## Publicar la versión web (Cloudflare, gratis)
```bash
flutter build web --release            # añade --dart-define-from-file=dart_defines.json para la versión conectada
npx wrangler deploy                    # usa wrangler.jsonc (Worker de archivos estáticos)
```

## Build APK
```bash
flutter build apk --dart-define-from-file=dart_defines.json
```

## Notas de seguridad
- La app no lleva credenciales de GCP: pide una URL firmada al servicio [`signer/`](signer/README.md)
  (Cloud Run) y sube el archivo con un `PUT`. La URL caduca a los 10 minutos y solo admite imágenes y audio.
- Las credenciales de HiveMQ se pasan con `--dart-define` y nunca se guardan en el repositorio.
