import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

const String kFirebaseDbUrl =
    'https://raksha-sos-5bfa3-default-rtdb.asia-southeast1.firebasedatabase.app';
const String kOwnerPin = '9999';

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
  bool _tripActive = false;
  String _tripPin = '1234';
  int _wrongPinCount = 0;
  String _gpsText = 'GPS Checking...';
  String _trackCode = 'RS-1001';
  Position? _cachedPosition;

  List<GuardianContact> _contacts = [];
  Timer? _liveSyncTimer;
  Timer? _autoSosTimer;
  int _timerSeconds = 15 * 60;
  bool _timerRunning = false;

  bool _ownerUnlocked = false;
  Map<String, dynamic>? _trackedData;
  List<Map<String, dynamic>> _allTrips = [];
  bool _loadingMonitor = false;

  final _fromCtrl = TextEditingController(text: 'Ghar');
  final _toCtrl = TextEditingController(text: 'Office');
  final _pinCtrl = TextEditingController(text: '1234');
  final _customMinCtrl = TextEditingController();
  final _contactNameCtrl = TextEditingController();
  final _contactPhoneCtrl = TextEditingController();
  final _searchTrackCtrl = TextEditingController();
  final _ownerPinCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _initUserData();
    _initLocation();
  }

  @override
  void dispose() {
    _liveSyncTimer?.cancel();
    _autoSosTimer?.cancel();
    super.dispose();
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
    if (await canLaunchUrl(uri)) await launchUrl(uri);
  }

  Future<void> _openGoogleMap(double lat, double lng) async {
    final Uri uri = Uri.parse('https://maps.google.com/?q=$lat,$lng');
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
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
    if (await canLaunchUrl(smsUri)) await launchUrl(smsUri);
  }

  Future<void> _triggerSos({bool silent = false}) async {
    setState(() => _sosActive = true);
    _startCloudSyncLoop('SOS_EMERGENCY');
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('SOS Cloud Alert Sent! Track ID: $_trackCode'),
          backgroundColor: Colors.redAccent,
        ),
      );
    }
    if (!silent && _contacts.isNotEmpty) {
      await _sendSmsToFirstGuardian('Urgent SOS');
    }
  }

  void _resolveSos() {
    setState(() => _sosActive = false);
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
                  _triggerSos(silent: true);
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
        _triggerSos(silent: false);
      } else {
        setState(() => _timerSeconds--);
      }
    });
  }

  Future<void> _fetchTrackedTrip() async {
    final code = _searchTrackCtrl.text.trim().toUpperCase();
    if (code.isEmpty) return;
    setState(() => _loadingMonitor = true);
    try {
      final res = await http.get(Uri.parse('$kFirebaseDbUrl/trips/$code.json'));
      final data = jsonDecode(res.body);
      setState(() => _trackedData = data is Map<String, dynamic> ? data : null);
    } catch (_) {
      setState(() => _trackedData = null);
    } finally {
      setState(() => _loadingMonitor = false);
    }
  }

  Future<void> _fetchAllOwnerTrips() async {
    setState(() => _loadingMonitor = true);
    try {
      final res = await http.get(Uri.parse('$kFirebaseDbUrl/trips.json'));
      final data = jsonDecode(res.body);
      final List<Map<String, dynamic>> list = [];
      if (data is Map<String, dynamic>) {
        data.forEach((key, val) {
          if (val is Map<String, dynamic>) list.add(val);
        });
      }
      setState(() => _allTrips = list);
    } catch (_) {
      setState(() => _allTrips = []);
    } finally {
      setState(() => _loadingMonitor = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      _buildSosTab(),
      _buildSafeTripTab(),
      _buildMonitorTab(),
      _buildContactsTab(),
    ];
    return Scaffold(
      appBar: AppBar(
        title: Text('RakshaSOS · $_trackCode', style: const TextStyle(fontSize: 16)),
        actions: [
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
          NavigationDestination(icon: Icon(Icons.radar), label: 'Monitor'),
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
          'Aapka Live Track ID: $_trackCode (Family ko share karein)',
          style: const TextStyle(fontSize: 12, color: Colors.lightBlueAccent),
        ),
        const SizedBox(height: 18),
        GestureDetector(
          onTap: () => _triggerSos(silent: false),
          child: Container(
            width: 180,
            height: 180,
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
        const SizedBox(height: 22),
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
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const FakeCallScreen()),
            ),
            icon: const Icon(Icons.phone_in_talk, color: Colors.greenAccent),
            label: const Text('Fake Incoming Call'),
          ),
        ),
        if (_sosActive) ...[
          const SizedBox(height: 12),
          TextButton(
            onPressed: _resolveSos,
            child: const Text('Main Safe Hoon (Close SOS)'),
          ),
        ],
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

  Widget _buildMonitorTab() {
    return ListView(
      children: [
        const Text('Family Live Track', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _searchTrackCtrl,
                decoration: const InputDecoration(hintText: 'Track ID dalein (e.g. RS-1234)'),
              ),
            ),
            const SizedBox(width: 8),
            ElevatedButton(onPressed: _fetchTrackedTrip, child: const Text('Track')),
          ],
        ),
        if (_loadingMonitor) const LinearProgressIndicator(),
        if (_trackedData != null)
          Card(
            margin: const EdgeInsets.only(top: 10),
            child: ListTile(
              title: Text('${_trackedData!['trackCode']} · ${_trackedData!['status']}'),
              subtitle: Text('${_trackedData!['from']} → ${_trackedData!['to']}\nUpdated: ${_trackedData!['updatedAt']}'),
              trailing: IconButton(
                icon: const Icon(Icons.map, color: Colors.greenAccent),
                onPressed: () => _openGoogleMap(
                  (_trackedData!['lat'] as num).toDouble(),
                  (_trackedData!['lng'] as num).toDouble(),
                ),
              ),
            ),
          ),
        const Divider(height: 32),
        const Text('Owner Dashboard (Sabhi Alerts & Saboot)', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        if (!_ownerUnlocked)
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _ownerPinCtrl,
                  obscureText: true,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(hintText: 'Owner PIN (9999)'),
                ),
              ),
              const SizedBox(width: 8),
              ElevatedButton(
                onPressed: () {
                  if (_ownerPinCtrl.text.trim() == kOwnerPin) {
                    setState(() => _ownerUnlocked = true);
                    _fetchAllOwnerTrips();
                  }
                },
                child: const Text('Unlock'),
              ),
            ],
          )
        else ...[
          ElevatedButton.icon(
            onPressed: _fetchAllOwnerTrips,
            icon: const Icon(Icons.refresh),
            label: const Text('Refresh All Live Trips'),
          ),
          const SizedBox(height: 8),
          ..._allTrips.map((t) {
            final isSos = t['status'] == 'SOS_EMERGENCY';
            return Card(
              color: isSos ? Colors.red.shade900.withOpacity(0.5) : null,
              child: ListTile(
                title: Text('${t['trackCode']} · ${t['status']}'),
                subtitle: Text('${t['from']} → ${t['to']} | ${t['lat']}, ${t['lng']}'),
                trailing: IconButton(
                  icon: const Icon(Icons.location_on, color: Colors.amberAccent),
                  onPressed: () => _openGoogleMap(
                    (t['lat'] as num).toDouble(),
                    (t['lng'] as num).toDouble(),
                  ),
                ),
              ),
            );
          }),
        ],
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
