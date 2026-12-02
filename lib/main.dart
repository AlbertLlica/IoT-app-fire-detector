import 'dart:async';
import 'dart:convert';

import 'package:audioplayers/audioplayers.dart';
import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import 'gcp_uploader.dart';
import 'mqtt_client_factory.dart';
import 'widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const FireDetectorApp());
}

class FireDetectorApp extends StatelessWidget {
  const FireDetectorApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Fire Detector',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      home: const DetectorPage(),
    );
  }
}

class DetectorPage extends StatefulWidget {
  const DetectorPage({super.key});

  @override
  State<DetectorPage> createState() => _DetectorPageState();
}

enum Conn { off, connecting, on, error }

class _DetectorPageState extends State<DetectorPage> {
  static const _host = String.fromEnvironment('MQTT_HOST');
  static const _username = String.fromEnvironment('MQTT_USERNAME');
  static const _password = String.fromEnvironment('MQTT_PASSWORD');
  static const _clientId =
      String.fromEnvironment('MQTT_CLIENT_ID', defaultValue: 'fire-detector-app');
  static const _autoAudioSeconds = 3;
  static const _cooldownSeconds = 60;

  bool get _mqttConfigured => _host.isNotEmpty;
  bool get _uploadEnabled => GcpStorageUploader.instance.enabled;

  MqttClient? _client;
  StreamSubscription<List<MqttReceivedMessage<MqttMessage>>>? _subscription;
  final _topicController = TextEditingController(text: 'iot/demo');
  Conn _conn = Conn.off;
  String? _connError;

  final _events = <DetectorEvent>[];
  bool _busy = false; // subiendo o procesando
  bool _processingAlert = false;
  DateTime? _lastAlert;
  int _cooldownLeft = 0;
  Timer? _cooldownTimer;

  CameraController? _camera;
  String? _cameraError;
  bool _cameraReady = false;
  String? _photoPath;
  String? _photoUrl;

  final _recorder = AudioRecorder();
  final _player = AudioPlayer();
  bool _recording = false;
  String? _audioPath;
  String? _audioUrl;

  @override
  void initState() {
    super.initState();
    _initCamera();
    if (_mqttConfigured) {
      _client = createMqttClient(_host, _clientId)
        ..logging(on: false)
        ..keepAlivePeriod = 20
        ..onDisconnected = () {
          _setConn(Conn.off);
        }
        ..onConnected = () {
          _setConn(Conn.on);
        }
        ..connectionMessage = MqttConnectMessage()
            .withClientIdentifier(_clientId)
            .authenticateAs(_username, _password)
            .startClean();
    }
    _log(
      EventKind.info,
      _mqttConfigured ? 'Listo para conectar al broker' : 'Modo demo',
      _mqttConfigured
          ? _host
          : 'Sin broker MQTT configurado: usa "Simular alerta" para probar el flujo.',
    );
  }

  @override
  void dispose() {
    _subscription?.cancel();
    _client?.disconnect();
    _topicController.dispose();
    _recorder.dispose();
    _player.dispose();
    _cooldownTimer?.cancel();
    _camera?.dispose();
    super.dispose();
  }

  /* ---------------- Utilidades ---------------- */

  void _setConn(Conn c) {
    if (mounted) setState(() => _conn = c);
  }

  void _log(EventKind kind, String title, [String? detail]) {
    setState(() {
      _events.insert(0, DetectorEvent(kind, title, detail));
      if (_events.length > 100) _events.removeLast();
    });
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  String _stamp() => DateTime.now().millisecondsSinceEpoch.toString();

  Future<String> _newAudioPath() async {
    if (kIsWeb) return 'audio_${_stamp()}.webm'; // en web el grabador devuelve un blob
    final dir = await getTemporaryDirectory();
    return '${dir.path}/audio_${_stamp()}.m4a';
  }

  RecordConfig get _recordConfig => RecordConfig(
        encoder: kIsWeb ? AudioEncoder.opus : AudioEncoder.aacLc,
        bitRate: 128000,
        sampleRate: 44100,
      );

  /* ---------------- MQTT ---------------- */

  Future<void> _connect() async {
    final client = _client;
    final topic = _topicController.text.trim();
    if (client == null || topic.isEmpty) return;

    setState(() {
      _conn = Conn.connecting;
      _connError = null;
    });
    try {
      final res = await client.connect(_username, _password);
      if (res?.state != MqttConnectionState.connected) {
        throw Exception('estado ${res?.state}');
      }
      await _subscription?.cancel();
      _subscription = client.updates?.listen(_onMessages);
      client.subscribe(topic, MqttQos.atMostOnce);
      _setConn(Conn.on);
      _log(EventKind.info, 'Conectado', 'Escuchando el tópico "$topic"');
    } catch (e) {
      client.disconnect();
      setState(() {
        _conn = Conn.error;
        _connError = '$e';
      });
      _log(EventKind.error, 'No se pudo conectar', '$e');
    }
  }

  Future<void> _disconnect() async {
    await _subscription?.cancel();
    _client?.disconnect();
    _setConn(Conn.off);
    _log(EventKind.info, 'Desconectado');
  }

  void _onMessages(List<MqttReceivedMessage<MqttMessage>> event) {
    for (final m in event) {
      final payload = m.payload as MqttPublishMessage;
      final text = MqttPublishPayload.bytesToStringAsString(payload.payload.message);
      _onAlert(m.topic, text.trim());
    }
  }

  void _publishPhoto(String fileName) {
    final client = _client;
    if (client?.connectionStatus?.state != MqttConnectionState.connected) return;
    final builder = MqttClientPayloadBuilder()..addString(jsonEncode({'photo': fileName}));
    client!.publishMessage('pic', MqttQos.atLeastOnce, builder.payload!);
    _log(EventKind.info, 'Publicado en "pic"', fileName);
  }

  /* ---------------- Flujo de alerta ---------------- */

  void _onAlert(String topic, String payload) {
    _log(EventKind.alert, 'Alerta del sensor', '[$topic] $payload');
    setState(() => _lastAlert = DateTime.now());
    if (_cooldownLeft == 0 && !_processingAlert && !_recording) {
      unawaited(_autoCapture());
    }
  }

  void _simulateAlert() {
    final temp = 55 + DateTime.now().second % 20;
    _onAlert('sensor/fuego', jsonEncode({'flama': 1, 'temperatura': temp, 'simulado': true}));
  }

  Future<void> _autoCapture() async {
    setState(() => _processingAlert = true);
    try {
      String? photo;
      if (_cameraReady) {
        photo = (await _camera!.takePicture()).path;
        setState(() => _photoPath = photo);
        _log(EventKind.info, 'Foto capturada automáticamente');
      } else {
        _log(EventKind.error, 'Sin cámara', 'Se omite la foto de la alerta');
      }

      String? audio;
      // Sin cámara (permiso denegado o sin dispositivo) no pedimos el micrófono:
      // así la demo web no interrumpe al visitante con otro permiso.
      if (_cameraReady && await _recorder.hasPermission()) {
        final path = await _newAudioPath();
        await _recorder.start(_recordConfig, path: path);
        setState(() => _recording = true);
        await Future.delayed(const Duration(seconds: _autoAudioSeconds));
        audio = await _recorder.stop() ?? path;
        setState(() {
          _recording = false;
          _audioPath = audio;
        });
        _log(EventKind.info, 'Audio grabado', '$_autoAudioSeconds s de sonido ambiente');
      }

      if (_uploadEnabled) {
        setState(() => _busy = true);
        if (photo != null) {
          final name = 'alerta_${_stamp()}.jpg';
          final url = await GcpStorageUploader.instance.uploadFile(filePath: photo, objectName: name);
          setState(() => _photoUrl = url);
          _log(EventKind.upload, 'Foto subida a Cloud Storage', url);
          _publishPhoto(name);
        }
        if (audio != null) {
          final url = await GcpStorageUploader.instance
              .uploadFile(filePath: audio, objectName: 'alerta_${_stamp()}.${kIsWeb ? 'webm' : 'm4a'}');
          setState(() => _audioUrl = url);
          _log(EventKind.upload, 'Audio subido a Cloud Storage', url);
        }
      } else {
        _log(EventKind.info, 'Subida desactivada', 'Compila con UPLOAD_SIGNER_URL para enviar a la nube');
      }
      _startCooldown();
    } catch (e) {
      _log(EventKind.error, 'Error en la captura automática', '$e');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _processingAlert = false;
          _recording = false;
        });
      }
    }
  }

  void _startCooldown() {
    _cooldownTimer?.cancel();
    setState(() => _cooldownLeft = _cooldownSeconds);
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      setState(() => _cooldownLeft--);
      if (_cooldownLeft <= 0) {
        t.cancel();
        _log(EventKind.info, 'Vigilando de nuevo', 'Terminó la espera entre capturas');
      }
    });
  }

  /* ---------------- Cámara y audio manual ---------------- */

  Future<void> _initCamera() async {
    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) throw Exception('no se encontró ninguna cámara');
      final controller = CameraController(cameras.first, ResolutionPreset.medium, enableAudio: false);
      await controller.initialize();
      if (!mounted) return;
      setState(() {
        _camera = controller;
        _cameraReady = true;
      });
    } catch (e) {
      if (mounted) setState(() => _cameraError = '$e');
    }
  }

  Future<void> _takePhoto() async {
    if (!_cameraReady) return _toast('La cámara no está lista');
    final shot = await _camera!.takePicture();
    setState(() {
      _photoPath = shot.path;
      _photoUrl = null;
    });
  }

  Future<void> _uploadPhoto() async {
    final path = _photoPath;
    if (path == null) return _toast('Primero toma una foto');
    if (!_uploadEnabled) return _toast('Subida desactivada en esta versión (modo demo)');
    setState(() => _busy = true);
    try {
      final name = 'foto_${_stamp()}.jpg';
      final url = await GcpStorageUploader.instance.uploadFile(filePath: path, objectName: name);
      setState(() => _photoUrl = url);
      _log(EventKind.upload, 'Foto subida a Cloud Storage', url);
      _publishPhoto(name);
    } catch (e) {
      _log(EventKind.error, 'Error al subir la foto', '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggleRecording() async {
    if (_recording) {
      final path = await _recorder.stop();
      setState(() {
        _recording = false;
        _audioPath = path ?? _audioPath;
        _audioUrl = null;
      });
      return;
    }
    if (!await _recorder.hasPermission()) return _toast('Permiso de micrófono denegado');
    final path = await _newAudioPath();
    await _recorder.start(_recordConfig, path: path);
    setState(() {
      _recording = true;
      _audioPath = path;
    });
  }

  Future<void> _playAudio() async {
    final path = _audioPath;
    if (path == null) return;
    try {
      await _player.stop();
      await _player.play(kIsWeb ? UrlSource(path) : DeviceFileSource(path));
    } catch (e) {
      _toast('No se pudo reproducir el audio: $e');
    }
  }

  Future<void> _uploadAudio() async {
    final path = _audioPath;
    if (path == null) return _toast('Graba un audio antes de enviarlo');
    if (!_uploadEnabled) return _toast('Subida desactivada en esta versión (modo demo)');
    setState(() => _busy = true);
    try {
      final url = await GcpStorageUploader.instance
          .uploadFile(filePath: path, objectName: 'audio_${_stamp()}.${kIsWeb ? 'webm' : 'm4a'}');
      setState(() => _audioUrl = url);
      _log(EventKind.upload, 'Audio subido a Cloud Storage', url);
    } catch (e) {
      _log(EventKind.error, 'Error al subir el audio', '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /* ---------------- UI ---------------- */

  (String, Color) get _connStyle => switch (_conn) {
        Conn.on => ('Conectado', AppColors.ok),
        Conn.connecting => ('Conectando…', AppColors.ember),
        Conn.error => ('Error de conexión', AppColors.danger),
        Conn.off => (_mqttConfigured ? 'Desconectado' : 'Modo demo', AppColors.muted),
      };

  @override
  Widget build(BuildContext context) {
    final (connLabel, connColor) = _connStyle;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 20,
        title: const Row(
          children: [
            Icon(Icons.local_fire_department, color: AppColors.fire),
            SizedBox(width: 8),
            Text('Fire Detector', style: TextStyle(fontWeight: FontWeight.w800)),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: StatusPill(label: connLabel, color: connColor),
          ),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, c) {
            final wide = c.maxWidth >= 900;
            final left = [_alertBanner(), _cameraCard(), _audioCard()];
            final right = [_connectionCard(), _eventsCard(wide)];
            const gap = SizedBox(height: 16);
            List<Widget> spaced(List<Widget> w) => [for (final x in w) ...[x, gap]];

            return SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1200),
                  child: wide
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(flex: 3, child: Column(children: spaced(left))),
                            const SizedBox(width: 16),
                            Expanded(flex: 2, child: Column(children: spaced(right))),
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: spaced([left[0], right[0], left[1], left[2], right[1]]),
                        ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _alertBanner() {
    final alerting = _processingAlert || _cooldownLeft > 0;
    final color = alerting ? AppColors.danger : AppColors.ok;
    final last = _lastAlert;
    final lastText = last == null
        ? 'Sin alertas registradas'
        : 'Última alerta a las ${last.hour.toString().padLeft(2, '0')}:${last.minute.toString().padLeft(2, '0')}';

    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: LinearGradient(
          colors: alerting
              ? [const Color(0xFF5A1414), const Color(0xFF3A1010)]
              : [const Color(0xFF123526), const Color(0xFF0F241B)],
        ),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(alerting ? Icons.local_fire_department : Icons.verified_user_outlined, color: color, size: 32),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _processingAlert
                          ? 'Alerta: capturando evidencia…'
                          : alerting
                              ? '¡Fuego detectado!'
                              : 'Vigilando',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
                    ),
                    Text(lastText, style: const TextStyle(color: AppColors.muted)),
                  ],
                ),
              ),
              FilledButton.icon(
                onPressed: _processingAlert ? null : _simulateAlert,
                style: FilledButton.styleFrom(backgroundColor: AppColors.fire),
                icon: const Icon(Icons.bolt),
                label: const Text('Simular alerta'),
              ),
            ],
          ),
          if (_cooldownLeft > 0) ...[
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: _cooldownLeft / _cooldownSeconds,
                minHeight: 6,
                color: AppColors.ember,
                backgroundColor: Colors.white10,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Próxima captura automática disponible en $_cooldownLeft s',
              style: const TextStyle(color: AppColors.muted, fontSize: 12),
            ),
          ],
        ],
      ),
    );
  }

  Widget _connectionCard() {
    return SectionCard(
      title: 'Broker MQTT',
      icon: Icons.hub_outlined,
      child: !_mqttConfigured
          ? const Text(
              'Esta versión no tiene broker configurado. Compílala con '
              '--dart-define=MQTT_HOST=… (y usuario y contraseña) para recibir '
              'las alertas reales del sensor.',
              style: TextStyle(color: AppColors.muted),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _topicController,
                  enabled: _conn != Conn.on,
                  decoration: const InputDecoration(
                    labelText: 'Tópico del sensor',
                    hintText: 'ej. sensores/fuego',
                    prefixIcon: Icon(Icons.tag),
                  ),
                ),
                const SizedBox(height: 12),
                _conn == Conn.on
                    ? OutlinedButton.icon(
                        onPressed: _disconnect,
                        icon: const Icon(Icons.link_off),
                        label: const Text('Desconectar'),
                      )
                    : FilledButton.icon(
                        onPressed: _conn == Conn.connecting ? null : _connect,
                        icon: const Icon(Icons.cloud_sync),
                        label: Text(_conn == Conn.connecting ? 'Conectando…' : 'Conectar y escuchar'),
                      ),
                if (_connError != null) ...[
                  const SizedBox(height: 8),
                  Text(_connError!, style: const TextStyle(color: AppColors.danger, fontSize: 12)),
                ],
              ],
            ),
    );
  }

  Widget _cameraCard() {
    Widget preview;
    if (_cameraError != null) {
      preview = _placeholder(Icons.videocam_off_outlined, 'Cámara no disponible\n$_cameraError');
    } else if (!_cameraReady) {
      preview = _placeholder(null, 'Esperando la cámara… (acepta el permiso del navegador)');
    } else {
      preview = AspectRatio(
        aspectRatio: _camera!.value.aspectRatio,
        child: CameraPreview(_camera!),
      );
    }

    return SectionCard(
      title: 'Cámara',
      icon: Icons.videocam_outlined,
      trailing: _cameraReady ? const StatusPill(label: 'En vivo', color: AppColors.danger) : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 340),
              child: Center(child: preview),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _busy || !_cameraReady ? null : _takePhoto,
                  icon: const Icon(Icons.camera_alt_outlined),
                  label: const Text('Tomar foto'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy || _photoPath == null ? null : _uploadPhoto,
                  icon: const Icon(Icons.cloud_upload_outlined),
                  label: const Text('Subir foto'),
                ),
              ),
            ],
          ),
          if (_photoPath != null) ...[
            const SizedBox(height: 12),
            const Text('Última captura', style: TextStyle(color: AppColors.muted, fontSize: 12)),
            const SizedBox(height: 6),
            CapturedImage(path: _photoPath!),
          ],
          if (_photoUrl != null) _urlLine(_photoUrl!),
        ],
      ),
    );
  }

  Widget _audioCard() {
    return SectionCard(
      title: 'Audio',
      icon: Icons.graphic_eq,
      trailing: _recording ? const StatusPill(label: 'Grabando', color: AppColors.danger) : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _processingAlert ? null : _toggleRecording,
                  style: _recording ? FilledButton.styleFrom(backgroundColor: AppColors.danger) : null,
                  icon: Icon(_recording ? Icons.stop : Icons.mic_none),
                  label: Text(_recording ? 'Detener' : 'Grabar'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _audioPath == null || _recording ? null : _playAudio,
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('Escuchar'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy || _audioPath == null || _recording ? null : _uploadAudio,
                  icon: const Icon(Icons.cloud_upload_outlined),
                  label: const Text('Subir'),
                ),
              ),
            ],
          ),
          if (_audioUrl != null) _urlLine(_audioUrl!),
        ],
      ),
    );
  }

  Widget _eventsCard(bool wide) {
    return SectionCard(
      title: 'Registro de eventos',
      icon: Icons.receipt_long_outlined,
      trailing: _events.isEmpty
          ? null
          : TextButton(onPressed: () => setState(_events.clear), child: const Text('Limpiar')),
      child: SizedBox(
        height: wide ? 520 : 320,
        child: _events.isEmpty
            ? const Center(child: Text('Sin eventos aún', style: TextStyle(color: AppColors.muted)))
            : ListView.separated(
                itemCount: _events.length,
                separatorBuilder: (_, _) => const Divider(height: 1, color: AppColors.line),
                itemBuilder: (_, i) => EventTile(event: _events[i]),
              ),
      ),
    );
  }

  Widget _placeholder(IconData? icon, String text) {
    return Container(
      height: 220,
      width: double.infinity,
      color: AppColors.surfaceHigh,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) Icon(icon, color: AppColors.muted, size: 36) else const CircularProgressIndicator(),
          const SizedBox(height: 10),
          Text(text, textAlign: TextAlign.center, style: const TextStyle(color: AppColors.muted)),
        ],
      ),
    );
  }

  Widget _urlLine(String url) => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Row(
          children: [
            const Icon(Icons.link, size: 16, color: AppColors.ok),
            const SizedBox(width: 6),
            Expanded(
              child: SelectableText(url, maxLines: 1, style: const TextStyle(fontSize: 12, color: AppColors.muted)),
            ),
          ],
        ),
      );
}
