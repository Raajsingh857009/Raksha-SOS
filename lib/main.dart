import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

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
  Position? _cachedPosition;

  List<GuardianContact> _contacts = [];

  final TextEditingController _fromCtrl = TextEditingController(text: 'Ghar');
  final TextEditingController _toCtrl = TextEditingController(text: 'Office');
  final TextEditingController _pinCtrl = TextEditingController(text: '1234');
  final TextEditingController _customMinCtrl = TextEditingController();
  final TextEditingController _contactNameCtrl = TextEditingController();
  final TextEditingController _contactPhoneCtrl = TextEditingController();

  int _timerSeconds = 15 * 60;
  Timer? _autoSosTimer;
  bool _timerRunning = false;

  @override
  void initState() {
    super.initState();
    _loadContacts();
    _initLocation();
  }

  Future<void> _loadContacts() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('raksha_contacts');
    if (raw != null) {
      final List decoded = jsonDecode(raw);
      setState(() {
        _contacts = decoded.map((e) => GuardianContact.fromJson(e)).toList();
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

  Future<void> _callNumber(String number) async {
    final Uri uri = Uri(scheme: 'tel', path: number);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri);
    }
  }

  Future<void> _triggerSos({bool silent = false}) async {
    setState(() => _sosActive = true);

    if (_contacts.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Pehle Contacts tab me apne Family ka number jodein!'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
      return;
    }

    final pos = _cachedPosition ?? await Geolocator.getLastKnownPosition();
    final mapLink = pos != null
        ? 'https://maps.google.com/?q=${pos.latitude},${pos.longitude}'
        : 'Location unavailable';

    final body = Uri.encodeComponent(
      'EMERGENCY SOS (${silent ? "Silent" : "Urgent"})! Meri live location: $mapLink - RakshaSOS',
    );
    final recipients = _contacts.map((c) => c.phone).join(',');
    final Uri smsUri = Uri.parse('sms:$recipients?body=$body');
    if (await canLaunchUrl(smsUri)) {
      await launchUrl(smsUri);
    }
    // Background refresh for latest coordinates
    _initLocation();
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

  void _openFakeCall() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const FakeCallScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pages = [_buildSosTab(), _buildSafeTripTab(), _buildContactsTab()];
    return Scaffold(
      appBar: AppBar(
        title: const Text('RakshaSOS'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Center(
              child: Text(_gpsText, style: const TextStyle(fontSize: 12, color: Colors.greenAccent)),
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
          NavigationDestination(icon: Icon(Icons.people), label: 'Contacts'),
        ],
      ),
    );
  }

  Widget _buildSosTab() {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (_contacts.isEmpty)
          Container(
            margin: const EdgeInsets.only(bottom: 16),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.amber.withOpacity(0.15),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.amber),
            ),
            child: const Text(
              'Tip: Pehle Contacts tab me apne Family ke numbers save karein.',
              style: TextStyle(fontSize: 12, color: Colors.amberAccent),
              textAlign: TextAlign.center,
            ),
          ),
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
        const SizedBox(height: 24),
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
            onPressed: _openFakeCall,
            icon: const Icon(Icons.phone_in_talk, color: Colors.greenAccent),
            label: const Text('Fake Incoming Call (Bachne Ke Liye)'),
          ),
        ),
        if (_sosActive) ...[
          const SizedBox(height: 14),
          TextButton(
            onPressed: () => setState(() => _sosActive = false),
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
        const Text('PIN-Locked Safe Trip', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const SizedBox(height: 10),
        TextField(controller: _fromCtrl, decoration: const InputDecoration(labelText: 'From')),
        TextField(controller: _toCtrl, decoration: const InputDecoration(labelText: 'To')),
        TextField(controller: _pinCtrl, obscureText: true, decoration: const InputDecoration(labelText: 'Safety PIN')),
        const SizedBox(height: 12),
        ElevatedButton(
          onPressed: _tripActive ? _showEndTripPinDialog : _startPinLockedTrip,
          child: Text(_tripActive ? 'Safe Pahuch Gayi (Enter PIN)' : 'Start PIN-Locked Trip'),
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

  Widget _buildContactsTab() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Family / Trusted Contacts', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _contactNameCtrl,
                decoration: const InputDecoration(hintText: 'Name (e.g. Papa)'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _contactPhoneCtrl,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(hintText: '+91 98XXXXXXXX'),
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
                  Text(
                    _accepted ? 'Connected' : 'Incoming Call...',
                    style: const TextStyle(color: Colors.greenAccent, fontSize: 16),
                  ),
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
