import 'dart:convert';

import 'package:cross_file/cross_file.dart';
import 'package:http/http.dart' as http;
import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;

/// Sube archivos a Cloud Storage con URLs firmadas.
///
/// La app no lleva credenciales: pide una URL de subida temporal al servicio
/// `signer/` (Cloud Run) y envía el archivo con un PUT a esa URL.
/// La URL del servicio se pasa al compilar: `--dart-define=UPLOAD_SIGNER_URL=https://...`
class GcpStorageUploader {
  GcpStorageUploader._();
  static final GcpStorageUploader instance = GcpStorageUploader._();

  static const String _signerUrl = String.fromEnvironment('UPLOAD_SIGNER_URL');

  /// false si la app se compiló sin `UPLOAD_SIGNER_URL` (modo demo: no sube nada).
  bool get enabled => _signerUrl.isNotEmpty;

  Future<String> uploadFile({
    required String filePath,
    String? objectName,
  }) async {
    if (_signerUrl.isEmpty) {
      throw Exception('Falta UPLOAD_SIGNER_URL (--dart-define).');
    }

    // XFile funciona con rutas locales (móvil/escritorio) y con blobs (web).
    final file = XFile(filePath);
    final bytes = await file.readAsBytes();
    final contentType =
        file.mimeType ?? lookupMimeType(filePath) ?? 'application/octet-stream';
    final name = objectName ?? p.basename(filePath);

    final signRes = await http.post(
      Uri.parse(_signerUrl),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'filename': name,
        'contentType': contentType,
        'size': bytes.length,
      }),
    );
    if (signRes.statusCode != 200) {
      throw Exception('No se pudo firmar la subida (${signRes.statusCode}): ${signRes.body}');
    }
    final signed = jsonDecode(signRes.body) as Map<String, dynamic>;

    final putRes = await http.put(
      Uri.parse(signed['uploadUrl'] as String),
      headers: {'Content-Type': contentType},
      body: bytes,
    );
    if (putRes.statusCode != 200) {
      throw Exception('Error al subir el archivo (${putRes.statusCode}).');
    }
    return signed['publicUrl'] as String;
  }
}
