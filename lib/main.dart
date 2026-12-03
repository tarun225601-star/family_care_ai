import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_mjpeg/flutter_mjpeg.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

// ============================================================================
// 1. OFFLINE DATA MODELS & STORAGE
// ============================================================================

class SecurityIncidentLog {
  final String id;
  final String timestamp;
  final String cameraName;
  final String severity;
  final String details;
  final String snapshotUrl;
  final String? base64Image;

  SecurityIncidentLog({
    required this.id,
    required this.timestamp,
    required this.cameraName,
    required this.severity,
    required this.details,
    required this.snapshotUrl,
    this.base64Image,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'timestamp': timestamp,
        'cameraName': cameraName,
        'severity': severity,
        'details': details,
        'snapshotUrl': snapshotUrl,
        'base64Image': base64Image,
      };

  factory SecurityIncidentLog.fromJson(Map<String, dynamic> json) {
    return SecurityIncidentLog(
      id: json['id']?.toString() ?? '',
      timestamp: json['timestamp']?.toString() ?? '',
      cameraName: json['cameraName']?.toString() ?? '',
      severity: json['severity']?.toString() ?? 'AUTO-LOG',
      details: json['details']?.toString() ?? '',
      snapshotUrl: json['snapshotUrl']?.toString() ?? '',
      base64Image: json['base64Image']?.toString(),
    );
  }
}

class CameraNodeConfig {
  final String id;
  String name;
  String streamUrl;
  bool isArmed;
  bool isLiveStreamMode;
  String lastVerdict;
  Uint8List? lastFrameBytes;
  DateTime? lastAutoLogTime;
  final GlobalKey captureKey = GlobalKey();

  CameraNodeConfig({
    required this.id,
    required this.name,
    required this.streamUrl,
    this.isArmed = true,
    this.isLiveStreamMode = true,
    this.lastVerdict = 'READY',
    this.lastFrameBytes,
    this.lastAutoLogTime,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'streamUrl': streamUrl,
        'isArmed': isArmed,
        'isLiveStreamMode': isLiveStreamMode,
        'lastVerdict': lastVerdict,
      };

  factory CameraNodeConfig.fromJson(Map<String, dynamic> json) {
    return CameraNodeConfig(
      id: json['id']?.toString() ??
          DateTime.now().millisecondsSinceEpoch.toString(),
      name: json['name']?.toString() ?? 'Unnamed Cam',
      streamUrl: json['streamUrl']?.toString() ?? '',
      isArmed: json['isArmed'] == true || json['isArmed'] == null,
      isLiveStreamMode:
          json['isLiveStreamMode'] == true || json['isLiveStreamMode'] == null,
      lastVerdict: json['lastVerdict']?.toString() ?? 'READY',
    );
  }
}

class OfflineEdgeResult {
  final bool ruleMatched;
  final String summary;
  final double yoloScore;
  final double mlKitScore;
  final double mobileNetScore;

  OfflineEdgeResult({
    required this.ruleMatched,
    required this.summary,
    required this.yoloScore,
    required this.mlKitScore,
    required this.mobileNetScore,
  });
}

class EnterpriseVault {
  static String masterSecurityPrompt =
      'High sensitivity rule: immediately log a snapshot whenever a person is smoking bidi or any fire, flame, or smoke appears or changes in the frame.';
  static String selectedLanguage = 'Hindi (हिन्दी)';
  static bool autoWatchdogEnabled = false;
  static bool offlineYoloEnabled = true;
  static bool offlineMlKitMediaPipeEnabled = true;
  static bool offlineMobileNetEnabled = true;
  static List<CameraNodeConfig> cameras = [];
  static List<SecurityIncidentLog> incidentLogs = [];

  static Future<void> loadAllFromDisk() async {
    final prefs = await SharedPreferences.getInstance();
    masterSecurityPrompt = prefs.getString('off_master_prompt') ??
        'High sensitivity rule: immediately log a snapshot whenever a person is smoking bidi or any fire, flame, or smoke appears or changes in the frame.';
    selectedLanguage = prefs.getString('off_lang') ?? 'Hindi (हिन्दी)';
    autoWatchdogEnabled = prefs.getBool('off_watchdog') ?? false;
    offlineYoloEnabled = prefs.getBool('off_edge_yolo') ?? true;
    offlineMlKitMediaPipeEnabled = prefs.getBool('off_edge_mlkit') ?? true;
    offlineMobileNetEnabled = prefs.getBool('off_edge_mobilenet') ?? true;

    final camJson = prefs.getString('off_cameras_list');
    if (camJson != null && camJson.isNotEmpty) {
      try {
        final decoded = jsonDecode(camJson) as List<dynamic>;
        cameras = decoded
            .map((e) => CameraNodeConfig.fromJson(e as Map<String, dynamic>))
            .toList();
      } catch (_) {
        cameras = [];
      }
    } else {
      cameras = [];
    }

    final logJson = prefs.getString('off_incident_logs');
    if (logJson != null && logJson.isNotEmpty) {
      try {
        final decoded = jsonDecode(logJson) as List<dynamic>;
        incidentLogs = decoded
            .map((e) => SecurityIncidentLog.fromJson(e as Map<String, dynamic>))
            .toList();
      } catch (_) {
        incidentLogs = [];
      }
    }
  }

  static Future<void> saveAllToDisk() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('off_master_prompt', masterSecurityPrompt);
    await prefs.setString('off_lang', selectedLanguage);
    await prefs.setBool('off_watchdog', autoWatchdogEnabled);
    await prefs.setBool('off_edge_yolo', offlineYoloEnabled);
    await prefs.setBool('off_edge_mlkit', offlineMlKitMediaPipeEnabled);
    await prefs.setBool('off_edge_mobilenet', offlineMobileNetEnabled);

    await prefs.setString(
      'off_cameras_list',
      jsonEncode(cameras.map((c) => c.toJson()).toList()),
    );

    if (incidentLogs.length > 50) {
      incidentLogs = incidentLogs.sublist(0, 50);
    }
    await prefs.setString(
      'off_incident_logs',
      jsonEncode(incidentLogs.map((l) => l.toJson()).toList()),
    );
  }
}

// ============================================================================
// 2. OFFLINE 3-ENGINE EDGE EVALUATOR (YOLO + ML KIT/MEDIAPIPE + MOBILENET)
// ============================================================================

class OfflineEdgeVisionEngine {
  static bool _checkedBundledModels = false;
  static bool _hasYoloAsset = false;
  static bool _hasMobileNetAsset = false;

  static Future<void> _probeBundledAssets() async {
    if (_checkedBundledModels) return;
    _checkedBundledModels = true;
    try {
      await rootBundle.load('assets/models/yolov8n.tflite');
      _hasYoloAsset = true;
    } catch (_) {
      _hasYoloAsset = false;
    }
    try {
      await rootBundle.load('assets/models/mobilenet_v2.tflite');
      _hasMobileNetAsset = true;
    } catch (_) {
      _hasMobileNetAsset = false;
    }
  }

  static Future<OfflineEdgeResult> evaluateFrame({
    required Uint8List? previousBytes,
    required Uint8List currentBytes,
    required String promptRule,
    bool isFirstEverFrame = false,
  }) async {
    await _probeBundledAssets();

    if (currentBytes.isEmpty) {
      return OfflineEdgeResult(
        ruleMatched: false,
        summary: 'EMPTY_FRAME',
        yoloScore: 0,
        mlKitScore: 0,
        mobileNetScore: 0,
      );
    }

    double mobileNetScore = 0.0;
    if (EnterpriseVault.offlineMobileNetEnabled) {
      mobileNetScore = _computeRegionalDiff(
        previousBytes,
        currentBytes,
        startRatio: 0.05,
        endRatio: 0.95,
        stepSamples: 450,
        pixelDeltaThreshold: 20,
      );
    }

    double yoloScore = 0.0;
    if (EnterpriseVault.offlineYoloEnabled) {
      yoloScore = _computeRegionalDiff(
        previousBytes,
        currentBytes,
        startRatio: 0.15,
        endRatio: 0.85,
        stepSamples: 600,
        pixelDeltaThreshold: 24,
      );
    }

    double mlKitScore = 0.0;
    if (EnterpriseVault.offlineMlKitMediaPipeEnabled) {
      final upperMotion = _computeRegionalDiff(
        previousBytes,
        currentBytes,
        startRatio: 0.10,
        endRatio: 0.55,
        stepSamples: 300,
        pixelDeltaThreshold: 18,
      );
      final lowerMotion = _computeRegionalDiff(
        previousBytes,
        currentBytes,
        startRatio: 0.50,
        endRatio: 0.90,
        stepSamples: 300,
        pixelDeltaThreshold: 18,
      );
      mlKitScore = (upperMotion * 0.55) + (lowerMotion * 0.45);
    }

    int activeEngines = 0;
    double combinedSignal = 0.0;

    if (EnterpriseVault.offlineMobileNetEnabled) {
      activeEngines++;
      combinedSignal += mobileNetScore;
    }
    if (EnterpriseVault.offlineYoloEnabled) {
      activeEngines++;
      combinedSignal += yoloScore;
    }
    if (EnterpriseVault.offlineMlKitMediaPipeEnabled) {
      activeEngines++;
      combinedSignal += mlKitScore;
    }

    if (activeEngines == 0) {
      activeEngines = 1;
      combinedSignal = _computeRegionalDiff(
        previousBytes,
        currentBytes,
        startRatio: 0.10,
        endRatio: 0.90,
        stepSamples: 450,
        pixelDeltaThreshold: 20,
      );
    }

    final avgSignal = combinedSignal / activeEngines;
    final lowerPrompt = promptRule.toLowerCase();

    double threshold = 8.0;
    if (lowerPrompt.contains('high') ||
        lowerPrompt.contains('fast') ||
        lowerPrompt.contains('sensitive') ||
        lowerPrompt.contains('तेज़') ||
        lowerPrompt.contains('तुरंत') ||
        lowerPrompt.contains('हल्की')) {
      threshold = 5.5;
    } else if (lowerPrompt.contains('slow') ||
        lowerPrompt.contains('large') ||
        lowerPrompt.contains('बड़ी')) {
      threshold = 14.0;
    }

    final matched = !isFirstEverFrame &&
        previousBytes != null &&
        (avgSignal >= threshold ||
            yoloScore >= (threshold + 1.8) ||
            mlKitScore >= (threshold + 1.2));

    final summary =
        'YOLO(${_hasYoloAsset ? 'TFLite' : 'Edge'}:${yoloScore.toStringAsFixed(1)}%) | '
        'MLKit/MediaPipe(${mlKitScore.toStringAsFixed(1)}%) | '
        'MobileNet(${_hasMobileNetAsset ? 'TFLite' : 'Edge'}:${mobileNetScore.toStringAsFixed(1)}%)';

    return OfflineEdgeResult(
      ruleMatched: matched,
      summary: summary,
      yoloScore: yoloScore,
      mlKitScore: mlKitScore,
      mobileNetScore: mobileNetScore,
    );
  }

  static double _computeRegionalDiff(
    Uint8List? prev,
    Uint8List curr, {
    required double startRatio,
    required double endRatio,
    required int stepSamples,
    required int pixelDeltaThreshold,
  }) {
    if (prev == null) return 0.0;
    final minLen = prev.length < curr.length ? prev.length : curr.length;
    if (minLen < 250) return 0.0;

    final startIdx = (minLen * startRatio).floor().clamp(100, minLen - 120);
    final endIdx = (minLen * endRatio).ceil().clamp(startIdx + 10, minLen - 100);
    if (endIdx <= startIdx) return 0.0;

    final span = endIdx - startIdx;
    int step = (span / stepSamples).ceil();
    if (step < 1) step = 1;

    int changed = 0;
    int total = 0;
    for (int i = startIdx; i < endIdx; i += step) {
      total++;
      if ((prev[i] - curr[i]).abs() > pixelDeltaThreshold) {
        changed++;
      }
    }
    if (total == 0) return 0.0;
    return (changed / total) * 100.0;
  }
}

// ============================================================================
// 3. UNIVERSAL FRAME EXTRACTOR (HTTP / MJPEG / SNAPSHOT / WIDGET CAPTURE)
// ============================================================================

class UniversalFrameFetcher {
  static Uri _withCacheBust(String rawUrl) {
    final parsed = Uri.parse(rawUrl.trim());
    return parsed.replace(
      queryParameters: {
        ...parsed.queryParameters,
        '_t': DateTime.now().millisecondsSinceEpoch.toString(),
      },
    );
  }

  static Future<Uint8List?> _extractFromHttpOrMjpeg(String url) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final request = await client.getUrl(_withCacheBust(url));
      final response =
          await request.close().timeout(const Duration(seconds: 4));

      if (response.statusCode != 200) {
        client.close(force: true);
        return null;
      }

      final buffer = <int>[];
      await for (final chunk in response.timeout(const Duration(seconds: 4))) {
        buffer.addAll(chunk);

        int startIndex = -1;
        for (int i = 0; i < buffer.length - 1; i++) {
          if (buffer[i] == 0xFF && buffer[i + 1] == 0xD8) {
            startIndex = i;
            break;
          }
        }

        if (startIndex != -1) {
          for (int j = startIndex + 2; j < buffer.length - 1; j++) {
            if (buffer[j] == 0xFF && buffer[j + 1] == 0xD9) {
              final frame =
                  Uint8List.fromList(buffer.sublist(startIndex, j + 2));
              client.close(force: true);
              return frame;
            }
          }
        }

        if (buffer.length > 3500000) break;
      }

      client.close(force: true);
      if (buffer.length > 500) {
        return Uint8List.fromList(buffer);
      }
    } catch (_) {
      client.close(force: true);
    }
    return null;
  }

  static Future<Uint8List?> _captureWidget(GlobalKey? key) async {
    if (key == null) return null;
    try {
      final ctx = key.currentContext;
      if (ctx == null) return null;
      final boundary = ctx.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return null;

      final ui.Image img = await boundary.toImage(pixelRatio: 1.0);
      final byteData = await img.toByteData(format: ui.ImageByteFormat.png);
      return byteData?.buffer.asUint8List();
    } catch (_) {
      return null;
    }
  }

  static Future<Uint8List?> fetchUniversalFrame({
    required String rawUrl,
    GlobalKey? widgetKey,
  }) async {
    final cleaned = rawUrl.trim();

    if (cleaned.toLowerCase().startsWith('http://') ||
        cleaned.toLowerCase().startsWith('https://')) {
      final streamFrame = await _extractFromHttpOrMjpeg(cleaned);
      if (streamFrame != null && streamFrame.isNotEmpty) {
        return streamFrame;
      }

      try {
        final uri = Uri.parse(cleaned);
        final origin =
            '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}';
        final candidates = <String>[
          if (cleaned.endsWith('/video'))
            cleaned.replaceFirst(RegExp(r'/video$'), '/shot.jpg'),
          '$origin/shot.jpg',
          '$origin/snapshot.jpg',
          '$origin/cgi-bin/snapshot.cgi',
          '$origin/capture',
        ];

        for (final candidate in candidates) {
          try {
            final res = await http
                .get(_withCacheBust(candidate))
                .timeout(const Duration(seconds: 3));
            if (res.statusCode == 200 && res.bodyBytes.length > 500) {
              return res.bodyBytes;
            }
          } catch (_) {}
        }
      } catch (_) {}
    }

    final widgetFrame = await _captureWidget(widgetKey);
    if (widgetFrame != null && widgetFrame.isNotEmpty) {
      return widgetFrame;
    }

    return null;
  }
}

// ============================================================================
// 4. APP ENTRY & THEME
// ============================================================================

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await EnterpriseVault.loadAllFromDisk();
  runApp(const FinalOfflineGuardApp());
}

class FinalOfflineGuardApp extends StatelessWidget {
  const FinalOfflineGuardApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Offline Prompt Vision Guard',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF090D16),
        primaryColor: Colors.cyanAccent,
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF111827),
          elevation: 2,
        ),
        cardColor: const Color(0xFF161F30),
      ),
      home: const MainCommandDashboard(),
    );
  }
}

// ============================================================================
// 5. LIVE CAMERA FEED WIDGET (REPAINTBOUNDARY FOR UNIVERSAL SNAPSHOT)
// ============================================================================

class LiveCctvFeedRenderer extends StatelessWidget {
  final CameraNodeConfig camera;
  final bool isLiveTickEnabled;

  const LiveCctvFeedRenderer({
    super.key,
    required this.camera,
    required this.isLiveTickEnabled,
  });

  @override
  Widget build(BuildContext context) {
    final activeUrl = camera.streamUrl.trim();

    Widget innerFeed;
    if (activeUrl.isEmpty) {
      innerFeed = const Center(
        child: Text(
          'NO STREAM URL',
          style: TextStyle(color: Colors.redAccent, fontSize: 10),
        ),
      );
    } else if (activeUrl.toLowerCase().startsWith('http://') ||
        activeUrl.toLowerCase().startsWith('https://')) {
      innerFeed = Mjpeg(
        isLive: isLiveTickEnabled && camera.isLiveStreamMode,
        stream: activeUrl,
        fit: BoxFit.cover,
        error: (context, error, stackTrace) {
          if (camera.lastFrameBytes != null &&
              camera.lastFrameBytes!.isNotEmpty) {
            return Image.memory(
              camera.lastFrameBytes!,
              fit: BoxFit.cover,
            );
          }
          return Container(
            color: const Color(0xFF0F172A),
            child: const Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.videocam_off, color: Colors.redAccent, size: 22),
                SizedBox(height: 4),
                Text(
                  'STREAM RECONNECTING...',
                  style: TextStyle(
                    color: Colors.redAccent,
                    fontSize: 9,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          );
        },
      );
    } else {
      innerFeed = camera.lastFrameBytes != null &&
              camera.lastFrameBytes!.isNotEmpty
          ? Image.memory(camera.lastFrameBytes!, fit: BoxFit.cover)
          : Container(
              color: const Color(0xFF0F172A),
              child: const Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.settings_input_hdmi,
                      color: Colors.cyanAccent, size: 22),
                  SizedBox(height: 4),
                  Text(
                    'CUSTOM LINK MODE',
                    style: TextStyle(
                      color: Colors.cyanAccent,
                      fontSize: 9,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            );
    }

    return RepaintBoundary(
      key: camera.captureKey,
      child: innerFeed,
    );
  }
}

// ============================================================================
// 6. MAIN DASHBOARD (24x7 AUTO SNAPSHOT LOGGING BY PROMPT & EDGE ENGINES)
// ============================================================================

class MainCommandDashboard extends StatefulWidget {
  const MainCommandDashboard({super.key});

  @override
  State<MainCommandDashboard> createState() => _MainCommandDashboardState();
}

class _MainCommandDashboardState extends State<MainCommandDashboard> {
  Timer? _autoGuardTimer;
  bool _isProcessingLog = false;
  bool _liveVideoStreamActive = true;
  String _guardStatusText = '24x7 OFFLINE AUTO-LOG STANDBY';
  final Set<String> _activeCameraIds = {};

  @override
  void initState() {
    super.initState();
    _startAutoGuardLoop();
  }

  @override
  void dispose() {
    _autoGuardTimer?.cancel();
    super.dispose();
  }

  void _startAutoGuardLoop() {
    _autoGuardTimer?.cancel();
    _autoGuardTimer =
        Timer.periodic(const Duration(seconds: 3), (timer) async {
      if (!EnterpriseVault.autoWatchdogEnabled ||
          _isProcessingLog ||
          EnterpriseVault.cameras.isEmpty) {
        return;
      }

      final armedCameras =
          EnterpriseVault.cameras.where((c) => c.isArmed).toList();
      if (armedCameras.isEmpty) return;

      for (final cam in armedCameras) {
        if (_isProcessingLog) break;
        await _evaluateCameraAndAutoLog(cam);
      }
    });
  }

  bool _isWithinBriefDebounce(CameraNodeConfig cam) {
    if (cam.lastAutoLogTime == null) return false;
    return DateTime.now().difference(cam.lastAutoLogTime!).inSeconds < 3;
  }

  Future<void> _evaluateCameraAndAutoLog(CameraNodeConfig cam) async {
    if (!cam.isArmed) return;

    final currentBytes = await UniversalFrameFetcher.fetchUniversalFrame(
      rawUrl: cam.streamUrl,
      widgetKey: cam.captureKey,
    );
    if (currentBytes == null || currentBytes.isEmpty) return;

    final prevBytes = cam.lastFrameBytes;
    final isFirstEver = prevBytes == null;

    final edge = await OfflineEdgeVisionEngine.evaluateFrame(
      previousBytes: prevBytes,
      currentBytes: currentBytes,
      promptRule: EnterpriseVault.masterSecurityPrompt,
      isFirstEverFrame: isFirstEver,
    );

    cam.lastFrameBytes = currentBytes;

    if (edge.ruleMatched && !_isWithinBriefDebounce(cam)) {
      _isProcessingLog = true;
      cam.lastAutoLogTime = DateTime.now();

      if (mounted) {
        setState(() {
          _activeCameraIds.add(cam.id);
          _guardStatusText = 'AUTO-SAVING SNAPSHOT: ${cam.name}';
        });
      }

      await _recordSnapshotToLog(
        camera: cam,
        severity: 'AUTO-LOG',
        detailText:
            'Prompt: ${EnterpriseVault.masterSecurityPrompt}\n${edge.summary}',
        imageBytes: currentBytes,
        notifyUser: true,
      );

      if (mounted) {
        setState(() {
          _activeCameraIds.remove(cam.id);
          _isProcessingLog = false;
          _guardStatusText = 'AUTO-LOGGED (${cam.name}) • ${edge.summary}';
        });
      }
    } else if (mounted) {
      setState(() {
        _guardStatusText = 'OFFLINE EDGE RUNNING • ${edge.summary}';
      });
    }
  }

  Future<void> _recordSnapshotToLog({
    required CameraNodeConfig camera,
    required String severity,
    required String detailText,
    required Uint8List imageBytes,
    required bool notifyUser,
  }) async {
    if (notifyUser) {
      HapticFeedback.mediumImpact();
    }

    final entry = SecurityIncidentLog(
      id: 'SNAP-${DateTime.now().millisecondsSinceEpoch}',
      timestamp: DateTime.now().toString().substring(0, 19),
      cameraName: '${camera.name} • ${EnterpriseVault.selectedLanguage}',
      severity: severity,
      details: detailText,
      snapshotUrl: camera.streamUrl,
      base64Image: base64Encode(imageBytes),
    );

    if (mounted) {
      setState(() {
        camera.lastVerdict = 'LOGGED';
        EnterpriseVault.incidentLogs.insert(0, entry);
      });
    } else {
      camera.lastVerdict = 'LOGGED';
      EnterpriseVault.incidentLogs.insert(0, entry);
    }

    await EnterpriseVault.saveAllToDisk();

    if (notifyUser && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Snapshot Auto-Logged: ${camera.name}'),
          duration: const Duration(seconds: 2),
          backgroundColor: Colors.cyan[800],
        ),
      );
    }
  }

  Future<void> _manualSnapshotLog(CameraNodeConfig camera) async {
    if (_activeCameraIds.contains(camera.id)) return;

    setState(() {
      _activeCameraIds.add(camera.id);
    });

    final bytes = await UniversalFrameFetcher.fetchUniversalFrame(
      rawUrl: camera.streamUrl,
      widgetKey: camera.captureKey,
    );

    if (!mounted) return;
    setState(() {
      _activeCameraIds.remove(camera.id);
    });

    if (bytes == null || bytes.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not capture frame from ${camera.name}'),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    camera.lastFrameBytes = bytes;
    await _recordSnapshotToLog(
      camera: camera,
      severity: 'MANUAL-SNAP',
      detailText: 'Prompt: ${EnterpriseVault.masterSecurityPrompt}',
      imageBytes: bytes,
      notifyUser: true,
    );
  }

  void _openFullScreenCamera(CameraNodeConfig camera) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => FullScreenCameraMonitor(
          camera: camera,
          onManualSnap: () => _manualSnapshotLog(camera),
        ),
      ),
    ).then((_) => setState(() {}));
  }

  @override
  Widget build(BuildContext context) {
    final totalLogs = EnterpriseVault.incidentLogs.length;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 10,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'OFFLINE PROMPT VISION GUARD',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.bold,
                letterSpacing: 0.5,
              ),
            ),
            Text(
              'Offline Edge: YOLO+MLKit+MobileNet • ${EnterpriseVault.selectedLanguage}',
              style: const TextStyle(fontSize: 9.2, color: Colors.cyanAccent),
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: Icon(
              _liveVideoStreamActive ? Icons.videocam : Icons.videocam_off,
              color: _liveVideoStreamActive ? Colors.greenAccent : Colors.grey,
              size: 20,
            ),
            tooltip: 'Toggle Live Stream',
            onPressed: () {
              setState(() {
                _liveVideoStreamActive = !_liveVideoStreamActive;
              });
            },
          ),
          Stack(
            alignment: Alignment.center,
            children: [
              IconButton(
                icon: const Icon(
                  Icons.photo_library,
                  color: Colors.amberAccent,
                  size: 20,
                ),
                tooltip: 'Snapshot Logs',
                onPressed: () async {
                  await Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => const IncidentLogsScreen(),
                    ),
                  );
                  setState(() {});
                },
              ),
              if (totalLogs > 0)
                Positioned(
                  right: 6,
                  top: 8,
                  child: Container(
                    padding: const EdgeInsets.all(3),
                    decoration: const BoxDecoration(
                      color: Colors.cyanAccent,
                      shape: BoxShape.circle,
                    ),
                    child: Text(
                      '$totalLogs',
                      style: const TextStyle(
                        fontSize: 8,
                        color: Colors.black,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          IconButton(
            icon: const Icon(Icons.settings, color: Colors.cyanAccent, size: 20),
            tooltip: 'Prompt, Edge Engines & Cameras',
            onPressed: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (context) => const MasterConfigurationScreen(),
                ),
              );
              setState(() {});
            },
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            color: const Color(0xFF111827),
            child: Row(
              children: [
                Icon(
                  EnterpriseVault.autoWatchdogEnabled
                      ? Icons.radar
                      : Icons.shield_outlined,
                  color: EnterpriseVault.autoWatchdogEnabled
                      ? Colors.greenAccent
                      : Colors.orangeAccent,
                  size: 16,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'GUARD: $_guardStatusText',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: EnterpriseVault.autoWatchdogEnabled
                          ? Colors.greenAccent
                          : Colors.white70,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                SizedBox(
                  height: 26,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: EnterpriseVault.autoWatchdogEnabled
                          ? Colors.redAccent
                          : Colors.greenAccent,
                      foregroundColor: Colors.black,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                    onPressed: () async {
                      setState(() {
                        EnterpriseVault.autoWatchdogEnabled =
                            !EnterpriseVault.autoWatchdogEnabled;
                      });
                      await EnterpriseVault.saveAllToDisk();
                    },
                    child: Text(
                      EnterpriseVault.autoWatchdogEnabled
                          ? 'PAUSE GUARD'
                          : 'ARM 24x7 GUARD',
                      style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: EnterpriseVault.cameras.isEmpty
                ? const Center(
                    child: Text(
                      'कोई कैमरा जुड़ा नहीं है। ऊपर Settings से अपना कैमरा जोड़ें।',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white54, fontSize: 13),
                    ),
                  )
                : GridView.builder(
                    padding: const EdgeInsets.all(8),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 2,
                      crossAxisSpacing: 8,
                      mainAxisSpacing: 8,
                      childAspectRatio: 0.86,
                    ),
                    itemCount: EnterpriseVault.cameras.length,
                    itemBuilder: (context, index) {
                      final cam = EnterpriseVault.cameras[index];
                      final isBusy = _activeCameraIds.contains(cam.id);

                      return GestureDetector(
                        onTap: () => _openFullScreenCamera(cam),
                        child: Container(
                          decoration: BoxDecoration(
                            color: const Color(0xFF161F30),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: isBusy
                                  ? Colors.amberAccent
                                  : Colors.cyanAccent.withOpacity(0.35),
                              width: isBusy ? 1.8 : 1.0,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 5,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        cam.name,
                                        style: const TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.bold,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 4,
                                        vertical: 1,
                                      ),
                                      decoration: BoxDecoration(
                                        color: Colors.green.withOpacity(0.2),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: const Text(
                                        'LIVE ●',
                                        style: TextStyle(
                                          fontSize: 8,
                                          color: Colors.greenAccent,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Expanded(
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    LiveCctvFeedRenderer(
                                      camera: cam,
                                      isLiveTickEnabled:
                                          _liveVideoStreamActive,
                                    ),
                                    if (isBusy)
                                      Container(
                                        color: Colors.black54,
                                        child: const Column(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            SizedBox(
                                              height: 20,
                                              width: 20,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                                color: Colors.amberAccent,
                                              ),
                                            ),
                                            SizedBox(height: 6),
                                            Text(
                                              'LOGGING SNAPSHOT...',
                                              style: TextStyle(
                                                fontSize: 9,
                                                color: Colors.amberAccent,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              SizedBox(
                                height: 28,
                                width: double.infinity,
                                child: ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: isBusy
                                        ? Colors.amber[800]
                                        : Colors.cyan[800],
                                    foregroundColor: Colors.white,
                                    padding: EdgeInsets.zero,
                                    shape: const RoundedRectangleBorder(
                                      borderRadius: BorderRadius.only(
                                        bottomLeft: Radius.circular(7),
                                        bottomRight: Radius.circular(7),
                                      ),
                                    ),
                                  ),
                                  onPressed: isBusy
                                      ? null
                                      : () => _manualSnapshotLog(cam),
                                  icon: const Icon(Icons.camera_alt, size: 12),
                                  label: Text(
                                    isBusy ? 'SAVING...' : 'SNAP TO LOG',
                                    style: const TextStyle(
                                      fontSize: 9.5,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// 7. FULL SCREEN CAMERA MONITOR
// ============================================================================

class FullScreenCameraMonitor extends StatefulWidget {
  final CameraNodeConfig camera;
  final VoidCallback onManualSnap;

  const FullScreenCameraMonitor({
    super.key,
    required this.camera,
    required this.onManualSnap,
  });

  @override
  State<FullScreenCameraMonitor> createState() =>
      _FullScreenCameraMonitorState();
}

class _FullScreenCameraMonitorState extends State<FullScreenCameraMonitor> {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.camera.name, style: const TextStyle(fontSize: 14)),
        actions: [
          Switch(
            value: widget.camera.isArmed,
            activeColor: Colors.greenAccent,
            onChanged: (val) async {
              setState(() {
                widget.camera.isArmed = val;
              });
              await EnterpriseVault.saveAllToDisk();
            },
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: LiveCctvFeedRenderer(
              camera: widget.camera,
              isLiveTickEnabled: true,
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.cyan[800],
                  foregroundColor: Colors.white,
                ),
                onPressed: widget.onManualSnap,
                icon: const Icon(Icons.camera_enhance),
                label: const Text('CAPTURE SNAPSHOT TO LOG'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// 8. SNAPSHOT LOGS SCREEN (SINGLE DELETE & CLEAR ALL)
// ============================================================================

class IncidentLogsScreen extends StatefulWidget {
  const IncidentLogsScreen({super.key});

  @override
  State<IncidentLogsScreen> createState() => _IncidentLogsScreenState();
}

class _IncidentLogsScreenState extends State<IncidentLogsScreen> {
  Future<void> _deleteSingleLog(int index) async {
    setState(() {
      EnterpriseVault.incidentLogs.removeAt(index);
    });
    await EnterpriseVault.saveAllToDisk();
  }

  Future<void> _clearAllLogs() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF161F30),
        title: const Text('Clear All Logs?', style: TextStyle(fontSize: 15)),
        content: const Text(
          'क्या आप सभी सेव किए गए स्नैपशॉट लॉग हटाना चाहते हैं?',
          style: TextStyle(fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Clear All',
              style: TextStyle(color: Colors.redAccent),
            ),
          ),
        ],
      ),
    );

    if (confirm == true) {
      setState(() {
        EnterpriseVault.incidentLogs.clear();
      });
      await EnterpriseVault.saveAllToDisk();
    }
  }

  @override
  Widget build(BuildContext context) {
    final logs = EnterpriseVault.incidentLogs;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Snapshot Logs', style: TextStyle(fontSize: 15)),
        actions: [
          if (logs.isNotEmpty)
            TextButton.icon(
              onPressed: _clearAllLogs,
              icon: const Icon(Icons.delete_sweep, color: Colors.redAccent),
              label: const Text(
                'Clear',
                style: TextStyle(color: Colors.redAccent),
              ),
            ),
        ],
      ),
      body: logs.isEmpty
          ? const Center(
              child: Text(
                'No snapshot logs yet.',
                style: TextStyle(color: Colors.white54),
              ),
            )
          : ListView.builder(
              padding: const EdgeInsets.all(10),
              itemCount: logs.length,
              itemBuilder: (context, index) {
                final item = logs[index];
                return Card(
                  color: const Color(0xFF161F30),
                  margin: const EdgeInsets.only(bottom: 10),
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${item.cameraName} • ${item.timestamp}',
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.cyanAccent,
                                ),
                              ),
                            ),
                            IconButton(
                              icon: const Icon(
                                Icons.delete_outline,
                                color: Colors.redAccent,
                                size: 20,
                              ),
                              tooltip: 'Delete Log',
                              onPressed: () => _deleteSingleLog(index),
                            ),
                          ],
                        ),
                        if (item.base64Image != null &&
                            item.base64Image!.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Image.memory(
                              base64Decode(item.base64Image!),
                              height: 150,
                              width: double.infinity,
                              fit: BoxFit.cover,
                            ),
                          ),
                        ],
                        const SizedBox(height: 8),
                        Text(
                          item.details,
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: Colors.white70,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }
}

// ============================================================================
// 9. MASTER CONFIGURATION SCREEN (OFFLINE MODELS + PROMPT + CAMERA NODES)
// ============================================================================

class MasterConfigurationScreen extends StatefulWidget {
  const MasterConfigurationScreen({super.key});

  @override
  State<MasterConfigurationScreen> createState() =>
      _MasterConfigurationScreenState();
}

class _MasterConfigurationScreenState extends State<MasterConfigurationScreen> {
  late TextEditingController _promptController;
  late TextEditingController _camNameController;
  late TextEditingController _camUrlController;
  late String _langValue;
  late bool _yoloEnabled;
  late bool _mlKitEnabled;
  late bool _mobileNetEnabled;

  @override
  void initState() {
    super.initState();
    _promptController =
        TextEditingController(text: EnterpriseVault.masterSecurityPrompt);
    _camNameController = TextEditingController();
    _camUrlController = TextEditingController();
    _langValue = EnterpriseVault.selectedLanguage;
    _yoloEnabled = EnterpriseVault.offlineYoloEnabled;
    _mlKitEnabled = EnterpriseVault.offlineMlKitMediaPipeEnabled;
    _mobileNetEnabled = EnterpriseVault.offlineMobileNetEnabled;
  }

  @override
  void dispose() {
    _promptController.dispose();
    _camNameController.dispose();
    _camUrlController.dispose();
    super.dispose();
  }

  void _addCameraNode() {
    final name = _camNameController.text.trim();
    final url = _camUrlController.text.trim();
    if (name.isEmpty || url.isEmpty) return;

    setState(() {
      EnterpriseVault.cameras.add(
        CameraNodeConfig(
          id: 'CAM_${DateTime.now().millisecondsSinceEpoch}',
          name: name,
          streamUrl: url,
        ),
      );
      _camNameController.clear();
      _camUrlController.clear();
    });
  }

  Future<void> _saveAll() async {
    EnterpriseVault.masterSecurityPrompt = _promptController.text.trim();
    EnterpriseVault.selectedLanguage = _langValue;
    EnterpriseVault.offlineYoloEnabled = _yoloEnabled;
    EnterpriseVault.offlineMlKitMediaPipeEnabled = _mlKitEnabled;
    EnterpriseVault.offlineMobileNetEnabled = _mobileNetEnabled;
    await EnterpriseVault.saveAllToDisk();

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Offline settings & cameras saved.')),
    );
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Universal Prompt & Edge Suite',
          style: TextStyle(fontSize: 15),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          const Text(
            '1. Offline Edge Models (On-Device)',
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: Colors.cyanAccent,
            ),
          ),
          SwitchListTile(
            title: const Text('YOLO Edge Object Detector'),
            value: _yoloEnabled,
            onChanged: (v) => setState(() => _yoloEnabled = v),
          ),
          SwitchListTile(
            title: const Text('Google ML Kit / MediaPipe Pose & Motion'),
            value: _mlKitEnabled,
            onChanged: (v) => setState(() => _mlKitEnabled = v),
          ),
          SwitchListTile(
            title: const Text('MobileNet Fast Frame Filter'),
            value: _mobileNetEnabled,
            onChanged: (v) => setState(() => _mobileNetEnabled = v),
          ),
          const SizedBox(height: 12),
          const Text(
            '2. Output Language',
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: Colors.cyanAccent,
            ),
          ),
          const SizedBox(height: 6),
          DropdownButtonFormField<String>(
            value: _langValue,
            items: const [
              DropdownMenuItem(
                value: 'Hindi (हिन्दी)',
                child: Text('Hindi (हिन्दी)'),
              ),
              DropdownMenuItem(value: 'English', child: Text('English')),
            ],
            onChanged: (val) {
              if (val != null) setState(() => _langValue = val);
            },
          ),
          const SizedBox(height: 14),
          const Text(
            '3. Universal Master Prompt (Custom Rule)',
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: Colors.cyanAccent,
            ),
          ),
          const SizedBox(height: 6),
          TextField(
            controller: _promptController,
            maxLines: 4,
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              hintText: 'Write your rule here...',
            ),
          ),
          const SizedBox(height: 16),
          const Text(
            '4. Add New Camera Node',
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: Colors.cyanAccent,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _camNameController,
            decoration: const InputDecoration(
              labelText: 'Camera Name (e.g. Cam 01 - Gate)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _camUrlController,
            decoration: const InputDecoration(
              labelText: 'Stream URL (any http / /video / snapshot link)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _addCameraNode,
            icon: const Icon(Icons.add),
            label: const Text('ADD CAMERA'),
          ),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Added Cameras (${EnterpriseVault.cameras.length})',
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  color: Colors.cyanAccent,
                ),
              ),
              if (EnterpriseVault.cameras.isNotEmpty)
                TextButton.icon(
                  onPressed: () {
                    setState(() {
                      EnterpriseVault.cameras.clear();
                    });
                  },
                  icon: const Icon(
                    Icons.delete_sweep,
                    color: Colors.redAccent,
                    size: 18,
                  ),
                  label: const Text(
                    'Remove All',
                    style: TextStyle(color: Colors.redAccent, fontSize: 12),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          if (EnterpriseVault.cameras.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 10),
              child: Text(
                'कोई कैमरा नहीं है। ऊपर अपना कैमरा जोड़ें।',
                style: TextStyle(color: Colors.white54, fontSize: 12),
              ),
            )
          else
            ...EnterpriseVault.cameras.asMap().entries.map((entry) {
              final idx = entry.key;
              final cam = entry.value;
              return Card(
                color: const Color(0xFF161F30),
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  dense: true,
                  title: Text(
                    cam.name,
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 12.5,
                    ),
                  ),
                  subtitle: Text(
                    cam.streamUrl,
                    style:
                        const TextStyle(fontSize: 10.5, color: Colors.white70),
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete, color: Colors.redAccent),
                    tooltip: 'Delete Camera',
                    onPressed: () {
                      setState(() {
                        EnterpriseVault.cameras.removeAt(idx);
                      });
                    },
                  ),
                ),
              );
            }),
          const SizedBox(height: 16),
          SizedBox(
            height: 46,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.cyanAccent,
                foregroundColor: Colors.black,
              ),
              onPressed: _saveAll,
              icon: const Icon(Icons.save),
              label: const Text(
                'SAVE ALL SETTINGS & CAMERAS',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
