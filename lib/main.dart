import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:audioplayers/audioplayers.dart';
import 'package:battery_plus/battery_plus.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

const String kFirebaseDbUrl =
    'https://raksha-sos-5bfa3-default-rtdb.asia-southeast1.firebasedatabase.app';

void main() {
  runApp(const RakshaSosApp());
}

class RakshaSosApp extends StatelessWidget {
  const RakshaSosApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'RakshaSOS',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0F172A),
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFFE11D48),
          brightness: Brightness.dark,
        ),
      ),
      home: const HomeScreen(),
    );
  }
}

class GuardianContact {
  final String name;
  final String phone;
  GuardianContact({required this.name, required this.phone});
  Map<String, dynamic> toJson() => {'name': name, 'phone': phone};
  factory GuardianContact.fromJson(Map<String, dynamic> json) =>
      GuardianContact(name: json['name'] ?? '', phone: json['phone'] ?? '');
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _tabIndex = 0;
  bool _sosActive = false;
  bool _sirenOn = false;
  bool _recordingAudio = false;
  bool _shakeEnabled = true;
  bool _tripActive = false;
  String _tripPin = '1234';
  int _wrongPinCount = 0;
  String _gpsText = 'GPS Checking...';
  String _trackCode = 'RS-1001';
  int _batteryLevel = 100;
  bool _lowBatterySent = false;
  Position? _cachedPosition;

  List<GuardianContact> _contacts = [];
  Timer? _liveSyncTimer;
  Timer? _autoSosTimer;
  Timer? _batteryTimer;
  Timer? _audioChunkTimer;
  int _timerSeconds = 15 * 60;
  bool _timerRunning = false;

  final AudioPlayer _sirenPlayer = AudioPlayer();
  final AudioRecorder _audioRecorder = AudioRecorder();
  final Battery _battery = Battery();
  StreamSubscription<AccelerometerEvent>? _shakeSub;
  final List<int> _shakeTimestamps = [];

  Map<String, dynamic>? _trackedData;
  bool _loadingTrack = false;

  final _fromCtrl = TextEditingController(text: 'Ghar');
  final _toCtrl = TextEditingController(text: 'Office');
  final _pinCtrl = TextEditingController(text: '1234');
  final _customMinCtrl = TextEditingController();
  final _contactNameCtrl = TextEditingController();
  final _contactPhoneCtrl = TextEditingController();
  final _searchTrackCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _initUserData();
    _initLocation();
    _initShakeDetector();
    _initBatteryMonitor();
  }

  @override
  void dispose() {
    _liveSyncTimer?.cancel();
    _autoSosTimer?.cancel();
    _batteryTimer?.cancel();
    _audioChunkTimer?.cancel();
    _shakeSub?.cancel();
    _sirenPlayer.dispose();
    _audioRecorder.dispose();
    super.dispose();
  }

  Uint8List _buildPoliceSirenWav() {
    const int sampleRate = 22050;
    const int seconds = 2;
    const int numSamples = sampleRate * seconds;
    const int dataSize = numSamples * 2;
    final bytes = ByteData(44 + dataSize);

    void writeStr(int offset, String s) {
      for (int i = 0; i < s.length; i++) {
        bytes.setUint8(offset + i, s.codeUnitAt(i));
      }
    }

    writeStr(0, 'RIFF');
    bytes.setUint32(4, 36 + dataSize, Endian.little);
    writeStr(8, 'WAVE');
    writeStr(12, 'fmt ');
    bytes.setUint32(16, 16, Endian.little);
    bytes.setUint16(20, 1, Endian.little);
    bytes.setUint16(22, 1, Endian.little);
    bytes.setUint32(24, sampleRate, Endian.little);
    bytes.setUint32(28, sampleRate * 2, Endian.little);
    bytes.setUint16(32, 2, Endian.little);
    bytes.setUint16(34, 16, Endian.little);
    writeStr(36, 'data');
    bytes.setUint32(40, dataSize, Endian.little);

    double phase = 0;
    for (int i = 0; i < numSamples; i++) {
      final t = i / sampleRate;
      final sweep = 0.5 - 0.5 * cos(2 * pi * t / seconds);
      final freq = 620.0 + 580.0 * sweep;
      phase += 2 * pi * freq / sampleRate;
      final sample = (sin(phase) * 0.95).clamp(-1.0, 1.0);
      bytes.setInt16(44 + i * 2, (sample * 32767).toInt(), Endian.little);
    }
    return bytes.buffer.asUint8List();
  }

  Future<void> _toggleSiren() async {
    setState(() => _sirenOn = !_sirenOn);
    if (_sirenOn) {
      await _sirenPlayer.setReleaseMode(ReleaseMode.loop);
      await _sirenPlayer.setVolume(1.0);
      await _sirenPlayer.play(BytesSource(_buildPoliceSirenWav()));
    } else {
      await _sirenPlayer.stop();
    }
  }

  void _initShakeDetector() {
    _shakeSub = accelerometerEventStream().listen((event) {
      if (!_shakeEnabled || _sosActive) return;
      final gForce = sqrt(event.x * event.x + event.y * event.y + event.z * event.z) / 9.81;
      if (gForce > 2.6) {
        final now = DateTime.now().millisecondsSinceEpoch;
        _shakeTimestamps.removeWhere((t) => now - t > 2500);
        _shakeTimestamps.add(now);
        if (_shakeTimestamps.length >= 3) {
          _shakeTimestamps.clear();
          _triggerSos(silent: false, reason: 'Shake-to-SOS');
        }
      }
    });
  }

  void _initBatteryMonitor() {
    _checkBattery();
    _batteryTimer = Timer.periodic(const Duration(seconds: 60), (_) => _checkBattery());
  }

  Future<void> _checkBattery() async {
    try {
      final level = await _battery.batteryLevel;
      if (mounted) setState(() => _batteryLevel = level);
      if (level <= 10 && !_lowBatterySent && (_tripActive || _sosActive)) {
        _lowBatterySent = true;
        await _pushToCloud(status: 'LOW_BATTERY_ALERT', logPoint: true);
      }
    } catch (_) {}
  }

  Future<void> _startCloudAudioLoop() async {
    try {
      if (!await _audioRecorder.hasPermission()) return;
      if (mounted) setState(() => _recordingAudio = true);
      await _recordAndUploadOneChunk();
      _audioChunkTimer?.cancel();
      _audioChunkTimer = Timer.periodic(const Duration(seconds: 16), (_) async {
        if (_sosActive) {
          await _recordAndUploadOneChunk();
        }
      });
    } catch (_) {}
  }

  Future<void> _recordAndUploadOneChunk() async {
    try {
      if (await _audioRecorder.isRecording()) {
        final stoppedPath = await _audioRecorder.stop();
        if (stoppedPath != null) {
          await _uploadAudioFileToFirebase(stoppedPath);
        }
      }
      if (!_sosActive) return;
      final dir = await getApplicationDocumentsDirectory();
      final filePath = '${dir.path}/sos_${DateTime.now().millisecondsSinceEpoch}.m4a';
      await _audioRecorder.start(
        const RecordConfig(bitRate: 24000, sampleRate: 16000, numChannels: 1),
        path: filePath,
      );
      Future.delayed(const Duration(seconds: 14), () async {
        if (await _audioRecorder.isRecording()) {
          final donePath = await _audioRecorder.stop();
          if (donePath != null) {
            await _uploadAudioFileToFirebase(donePath);
          }
        }
      });
    } catch (_) {}
  }

  Future<void> _uploadAudioFileToFirebase(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty || bytes.length > 900000) return;
      final b64 = base64Encode(bytes);
      await http.post(
        Uri.parse('$kFirebaseDbUrl/trips/$_trackCode/audio_clips.json'),
        body: jsonEncode({
          'base64': b64,
          'time': DateTime.now().toIso8601String(),
          'lat': _cachedPosition?.latitude ?? 0.0,
          'lng': _cachedPosition?.longitude ?? 0.0,
        }),
      );
    } catch (_) {}
  }

  Future<void> _stopCloudAudioLoop() async {
    _audioChunkTimer?.cancel();
    try {
      if (await _audioRecorder.isRecording()) {
        final path = await _audioRecorder.stop();
        if (path != null) await _uploadAudioFileToFirebase(path);
      }
    } catch (_) {}
    if (mounted) setState(() => _recordingAudio = false);
  }

  Future<void> _initUserData() async {
    final prefs = await SharedPreferences.getInstance();
    String? code = prefs.getString('raksha_track_code');
    if (code == null) {
      code = 'RS-${1000 + Random().nextInt(9000)}';
      await prefs.setString('raksha_track_code', code);
    }
    final raw = prefs.getString('raksha_contacts');
    List<GuardianContact> loaded = [];
    if (raw != null) {
      final List decoded = jsonDecode(raw);
      loaded = decoded.map((e) => GuardianContact.fromJson(e)).toList();
    }
    if (mounted) {
      setState(() {
        _trackCode = code!;
        _contacts = loaded;
      });
    }
  }

  Future<void> _saveContacts() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'raksha_contacts',
      jsonEncode(_contacts.map((c) => c.toJson()).toList()),
    );
  }

  Future<void> _initLocation() async {
    LocationPermission perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.deniedForever || perm == LocationPermission.denied) {
      if (mounted) setState(() => _gpsText = 'GPS Off');
      return;
    }
    final last = await Geolocator.getLastKnownPosition();
    if (last != null && mounted) {
      setState(() {
        _cachedPosition = last;
        _gpsText = '${last.latitude.toStringAsFixed(4)}, ${last.longitude.toStringAsFixed(4)}';
      });
    }
    try {
      final curr = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high);
      if (mounted) {
        setState(() {
          _cachedPosition = curr;
          _gpsText = '${curr.latitude.toStringAsFixed(4)}, ${curr.longitude.toStringAsFixed(4)}';
        });
      }
    } catch (_) {}
  }

  Future<void> _pushToCloud({required String status, bool logPoint = false}) async {
    try {
      Position? pos = _cachedPosition;
      try {
        pos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high);
        if (mounted) {
          setState(() {
            _cachedPosition = pos;
            _gpsText = '${pos!.latitude.toStringAsFixed(4)}, ${pos.longitude.toStringAsFixed(4)}';
          });
        }
      } catch (_) {}

      final now = DateTime.now().toIso8601String();
      final payload = {
        'trackCode': _trackCode,
        'status': status,
        'from': _fromCtrl.text.trim(),
        'to': _toCtrl.text.trim(),
        'lat': pos?.latitude ?? 0.0,
        'lng': pos?.longitude ?? 0.0,
        'battery': _batteryLevel,
        'audioEvidence': _recordingAudio,
        'updatedAt': now,
      };
      await http.patch(
        Uri.parse('$kFirebaseDbUrl/trips/$_trackCode.json'),
        body: jsonEncode(payload),
      );
      if (logPoint && pos != null) {
        await http.post(
          Uri.parse('$kFirebaseDbUrl/trips/$_trackCode/evidence_trail.json'),
          body: jsonEncode({
            'lat': pos.latitude,
            'lng': pos.longitude,
            'status': status,
            'time': now,
          }),
        );
      }
    } catch (_) {}
  }

  void _startCloudSyncLoop(String status) {
    _liveSyncTimer?.cancel();
    _pushToCloud(status: status, logPoint: true);
    _liveSyncTimer = Timer.periodic(const Duration(seconds: 8), (_) {
      final currentStatus = _sosActive ? 'SOS_EMERGENCY' : (_tripActive ? 'LIVE_TRIP' : 'SAFE');
      _pushToCloud(status: currentStatus, logPoint: true);
    });
  }

  Future<void> _callNumber(String number) async {
    final Uri uri = Uri(scheme: 'tel', path: number);
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _openGoogleMap(double lat, double lng) async {
    final Uri uri = Uri.parse('https://www.google.com/maps/search/?api=1&query=$lat,$lng');
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _sendSmsToFirstGuardian(String reason) async {
    if (_contacts.isEmpty) return;
    final pos = _cachedPosition;
    final mapLink = pos != null
        ? 'https://maps.google.com/?q=${pos.latitude},${pos.longitude}'
        : 'Location pending';
    final body = Uri.encodeComponent(
      'EMERGENCY SOS ($reason)! Track ID: $_trackCode | Location: $mapLink - RakshaSOS',
    );
    final Uri smsUri = Uri.parse('sms:${_contacts.first.phone}?body=$body');
    await launchUrl(smsUri, mode: LaunchMode.externalApplication);
  }

  Future<void> _triggerSos({bool silent = false, String reason = '1-Tap SOS'}) async {
    setState(() => _sosActive = true);
    _startCloudAudioLoop();
    _startCloudSyncLoop('SOS_EMERGENCY');
    if (!silent && !_sirenOn) await _toggleSiren();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('SOS ($reason) + Cloud Audio Recording ON! ID: $_trackCode'),
          backgroundColor: Colors.redAccent,
        ),
      );
    }
    if (!silent && _contacts.isNotEmpty) {
      await _sendSmsToFirstGuardian(reason);
    }
  }

  Future<void> _resolveSos() async {
    setState(() => _sosActive = false);
    if (_sirenOn) await _toggleSiren();
    await _stopCloudAudioLoop();
    if (!_tripActive) _liveSyncTimer?.cancel();
    _pushToCloud(status: _tripActive ? 'LIVE_TRIP' : 'SAFE_CLOSED', logPoint: true);
  }

  void _startPinLockedTrip() {
    if (_pinCtrl.text.trim().length < 4) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Kam se kam 4-digit PIN set karein')),
      );
      return;
    }
    setState(() {
      _tripPin = _pinCtrl.text.trim();
      _tripActive = true;
      _wrongPinCount = 0;
      _lowBatterySent = false;
    });
    _startCloudSyncLoop('LIVE_TRIP');
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Live Trip Started! Family Track ID: $_trackCode')),
    );
  }

  void _showEndTripPinDialog() {
    final verifyCtrl = TextEditingController();
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('PIN Dalein (Location Band Karein)'),
        content: TextField(
          controller: verifyCtrl,
          obscureText: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(hintText: '4-digit PIN'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () {
              if (verifyCtrl.text.trim() == _tripPin) {
                setState(() {
                  _tripActive = false;
                  _wrongPinCount = 0;
                });
                if (!_sosActive) _liveSyncTimer?.cancel();
                _pushToCloud(status: 'SAFE_ARRIVED', logPoint: true);
                Navigator.pop(ctx);
              } else {
                _wrongPinCount++;
                if (_wrongPinCount >= 2) {
                  Navigator.pop(ctx);
                  _triggerSos(silent: true, reason: 'Wrong PIN Alert');
                }
              }
            },
            child: const Text('Verify & Stop'),
          ),
        ],
      ),
    );
  }

  void _startAutoSosTimer(int minutes) {
    _autoSosTimer?.cancel();
    setState(() {
      _timerSeconds = minutes * 60;
      _timerRunning = true;
    });
    _autoSosTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (_timerSeconds <= 1) {
        t.cancel();
        setState(() => _timerRunning = false);
        _triggerSos(silent: false, reason: 'Timer Expired');
      } else {
        setState(() => _timerSeconds--);
      }
    });
  }

  Future<void> _fetchTrackedTrip() async {
    final code = _searchTrackCtrl.text.trim().toUpperCase();
    if (code.isEmpty) return;
    setState(() => _loadingTrack = true);
    try {
      final res = await http.get(Uri.parse('$kFirebaseDbUrl/trips/$code.json'));
      final data = jsonDecode(res.body);
      setState(() => _trackedData = data is Map<String, dynamic> ? data : null);
    } catch (_) {
      setState(() => _trackedData = null);
    } finally {
      setState(() => _loadingTrack = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      _buildSosTab(),
      _buildSafeTripTab(),
      _buildFamilyTrackTab(),
      _buildContactsTab(),
    ];
    return Scaffold(
      appBar: AppBar(
        title: Text('RakshaSOS · $_trackCode', style: const TextStyle(fontSize: 16)),
        actions: [
          IconButton(
            onPressed: _toggleSiren,
            icon: Icon(_sirenOn ? Icons.volume_off : Icons.campaign,
                color: _sirenOn ? Colors.redAccent : Colors.amberAccent),
            tooltip: 'Police Siren',
          ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Center(
              child: Text(_gpsText, style: const TextStyle(fontSize: 11, color: Colors.greenAccent)),
            ),
          ),
        ],
      ),
      body: Padding(padding: const EdgeInsets.all(16), child: pages[_tabIndex]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex,
        onDestinationSelected: (i) => setState(() => _tabIndex = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.shield), label: 'SOS'),
          NavigationDestination(icon: Icon(Icons.lock), label: 'Safe Trip'),
          NavigationDestination(icon: Icon(Icons.location_searching), label: 'Track'),
          NavigationDestination(icon: Icon(Icons.people), label: 'Contacts'),
        ],
      ),
    );
  }

  Widget _buildSosTab() {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          'Track ID: $_trackCode · Battery: $_batteryLevel%',
          style: const TextStyle(fontSize: 12, color: Colors.lightBlueAccent),
        ),
        if (_recordingAudio)
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text('Cloud Audio Recording ON...',
                style: TextStyle(fontSize: 12, color: Colors.redAccent, fontWeight: FontWeight.bold)),
          ),
        const SizedBox(height: 16),
        GestureDetector(
          onTap: () => _triggerSos(silent: false),
          child: Container(
            width: 172,
            height: 172,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _sosActive ? Colors.red.shade900 : const Color(0xFFE11D48),
              boxShadow: [BoxShadow(color: Colors.red.withOpacity(0.45), blurRadius: 24)],
            ),
            child: Center(
              child: Text(
                _sosActive ? 'ACTIVE' : 'SOS',
                style: const TextStyle(fontSize: 34, fontWeight: FontWeight.bold, color: Colors.white),
              ),
            ),
          ),
        ),
        const SizedBox(height: 18),
        Row(
          children: [
            Expanded(
              child: ElevatedButton.icon(
                onPressed: () => _callNumber('112'),
                icon: const Icon(Icons.call),
                label: const Text('Police (112)'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => _callNumber('181'),
                icon: const Icon(Icons.support_agent),
                label: const Text('Women 181'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _toggleSiren,
                icon: Icon(_sirenOn ? Icons.stop_circle : Icons.campaign,
                    color: _sirenOn ? Colors.redAccent : Colors.amberAccent),
                label: Text(_sirenOn ? 'Stop Siren' : 'Police Siren'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const FakeCallScreen()),
                ),
                icon: const Icon(Icons.phone_in_talk, color: Colors.greenAccent),
                label: const Text('Fake Call'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        SwitchListTile(
          dense: true,
          title: const Text('Shake-to-SOS (3x phone hilane par)', style: TextStyle(fontSize: 13)),
          value: _shakeEnabled,
          onChanged: (v) => setState(() => _shakeEnabled = v),
        ),
        if (_sosActive)
          TextButton(
            onPressed: _resolveSos,
            child: const Text('Main Safe Hoon (Close SOS)'),
          ),
      ],
    );
  }

  Widget _buildSafeTripTab() {
    final mins = (_timerSeconds ~/ 60).toString().padLeft(2, '0');
    final secs = (_timerSeconds % 60).toString().padLeft(2, '0');
    return ListView(
      children: [
        const Text('PIN-Locked Live Trip', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        TextField(controller: _fromCtrl, decoration: const InputDecoration(labelText: 'From')),
        TextField(controller: _toCtrl, decoration: const InputDecoration(labelText: 'To')),
        TextField(controller: _pinCtrl, obscureText: true, decoration: const InputDecoration(labelText: 'Safety PIN')),
        const SizedBox(height: 12),
        ElevatedButton(
          onPressed: _tripActive ? _showEndTripPinDialog : _startPinLockedTrip,
          child: Text(_tripActive ? 'Safe Pahuch Gayi (Enter PIN)' : 'Start Live Trip (Cloud + PIN)'),
        ),
        const Divider(height: 32),
        Text('Auto-SOS Timer: $mins:$secs', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _customMinCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(hintText: 'Custom minutes (e.g. 45)'),
              ),
            ),
            const SizedBox(width: 8),
            ElevatedButton(
              onPressed: () {
                final m = int.tryParse(_customMinCtrl.text.trim());
                if (m != null && m > 0) _startAutoSosTimer(m);
              },
              child: Text(_timerRunning ? 'Restart' : 'Start'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildFamilyTrackTab() {
    return ListView(
      children: [
        const Text('Family Live Track', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const SizedBox(height: 6),
        const Text(
          'Apne parivar ke kisi sadasya ka Track ID dalkar unki live location dekhein.',
          style: TextStyle(fontSize: 12, color: Colors.white70),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _searchTrackCtrl,
                decoration: const InputDecoration(hintText: 'Track ID dalein (e.g. RS-4807)'),
              ),
            ),
            const SizedBox(width: 8),
            ElevatedButton(onPressed: _fetchTrackedTrip, child: const Text('Track')),
          ],
        ),
        if (_loadingTrack) const LinearProgressIndicator(),
        if (_trackedData != null)
          Card(
            margin: const EdgeInsets.only(top: 14),
            child: ListTile(
              title: Text('${_trackedData!['trackCode']} · ${_trackedData!['status']}'),
              subtitle: Text('${_trackedData!['from']} → ${_trackedData!['to']}\nUpdated: ${_trackedData!['updatedAt']}'),
              trailing: IconButton(
                icon: const Icon(Icons.map, color: Colors.greenAccent, size: 30),
                onPressed: () => _openGoogleMap(
                  (_trackedData!['lat'] as num).toDouble(),
                  (_trackedData!['lng'] as num).toDouble(),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildContactsTab() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Family / Trusted Contacts', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextField(controller: _contactNameCtrl, decoration: const InputDecoration(hintText: 'Name')),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _contactPhoneCtrl,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(hintText: '10-digit Phone'),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.add_circle, color: Colors.greenAccent, size: 32),
              onPressed: () {
                final n = _contactNameCtrl.text.trim();
                final p = _contactPhoneCtrl.text.trim();
                if (n.isEmpty || p.isEmpty) return;
                setState(() {
                  _contacts.add(GuardianContact(name: n, phone: p));
                  _contactNameCtrl.clear();
                  _contactPhoneCtrl.clear();
                });
                _saveContacts();
              },
            ),
          ],
        ),
        const SizedBox(height: 12),
        Expanded(
          child: _contacts.isEmpty
              ? const Center(child: Text('Abhi koi contact nahi hai. Upar se jodein.'))
              : ListView.builder(
                  itemCount: _contacts.length,
                  itemBuilder: (_, i) {
                    final c = _contacts[i];
                    return Card(
                      child: ListTile(
                        title: Text(c.name),
                        subtitle: Text(c.phone),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete, color: Colors.redAccent),
                          onPressed: () {
                            setState(() => _contacts.removeAt(i));
                            _saveContacts();
                          },
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class FakeCallScreen extends StatefulWidget {
  const FakeCallScreen({super.key});
  @override
  State<FakeCallScreen> createState() => _FakeCallScreenState();
}

class _FakeCallScreenState extends State<FakeCallScreen> {
  bool _accepted = false;
  int _secs = 0;
  Timer? _t;

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final m = (_secs ~/ 60).toString().padLeft(2, '0');
    final s = (_secs % 60).toString().padLeft(2, '0');
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 60),
              child: Column(
                children: [
                  Text(_accepted ? 'Connected' : 'Incoming Call...',
                      style: const TextStyle(color: Colors.greenAccent, fontSize: 16)),
                  const SizedBox(height: 20),
                  const CircleAvatar(radius: 46, child: Icon(Icons.person, size: 46)),
                  const SizedBox(height: 16),
                  const Text('Papa', style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  Text(_accepted ? '$m:$s' : 'Mobile +91 98100 ••••1',
                      style: const TextStyle(color: Colors.white70)),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 50),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  FloatingActionButton(
                    heroTag: 'decline',
                    backgroundColor: Colors.red,
                    onPressed: () => Navigator.pop(context),
                    child: const Icon(Icons.call_end),
                  ),
                  if (!_accepted)
                    FloatingActionButton(
                      heroTag: 'accept',
                      backgroundColor: Colors.green,
                      onPressed: () {
                        setState(() => _accepted = true);
                        _t = Timer.periodic(const Duration(seconds: 1), (_) {
                          setState(() => _secs++);
                        });
                      },
                      child: const Icon(Icons.call),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
