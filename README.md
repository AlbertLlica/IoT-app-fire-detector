# Flutter Multiplatform – MQTT + Carga a GCP

App Flutter (web/móvil) que:
- Se conecta a HiveMQ Cloud vía MQTT.
- Captura foto (cámara) y audio (micrófono), los sube a Google Cloud Storage usando un service account (lib/gcp.json) y muestra las URLs.
- En móvil permite previsualizar la foto y reproducir el audio grabado.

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
1) Conectar y suscribir a un tópico MQTT.
2) Tomar foto → se muestra preview → “Enviar foto” sube a GCP y muestra la URL.
3) Grabar audio → “Reproducir” para escucharlo → “Enviar audio” lo sube a GCP y muestra la URL.

## Build APK
```bash
flutter build apk --dart-define-from-file=dart_defines.json
```

## Notas de seguridad
- La app no lleva credenciales de GCP: pide una URL firmada al servicio [`signer/`](signer/README.md)
  (Cloud Run) y sube el archivo con un `PUT`. La URL caduca a los 10 minutos y solo admite imágenes y audio.
- Las credenciales de HiveMQ se pasan con `--dart-define` y nunca se guardan en el repositorio.
