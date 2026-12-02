import 'dart:async';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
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
  String _gpsText = 'GPS Ready';

  final TextEditingController _fromCtrl = TextEditingController(text: 'Ghar');
  final TextEditingController _toCtrl = TextEditingController(text: 'Office');
  final TextEditingController _pinCtrl = TextEditingController(text: '1234');
  final TextEditingController _customMinCtrl = TextEditingController();

  int _timerSeconds = 15 * 60;
  Timer? _autoSosTimer;
  bool _timerRunning = false;

  final List<String> _guardianNumbers = ['+919811122334', '+919810055667'];

  Future<Position?> _getLocation() async {
    LocationPermission perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.deniedForever || perm == LocationPermission.denied) {
      return null;
    }
    return Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high);
  }

  Future<void> _callNumber(String number) async {
    final Uri uri = Uri(scheme: 'tel', path: number);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri);
    }
  }

  Future<void> _sendOfflineSmsAlert(String reason) async {
    final pos = await _getLocation();
    final mapLink = pos != null
        ? 'https://maps.google.com/?q=${pos.latitude},${pos.longitude}'
        : 'Location unavailable';

    if (pos != null && mounted) {
      setState(() {
        _gpsText = '${pos.latitude.toStringAsFixed(4)}, ${pos.longitude.toStringAsFixed(4)}';
      });
    }

    final body = Uri.encodeComponent(
      'EMERGENCY SOS ($reason)! Meri live location: $mapLink - RakshaSOS',
    );
    final recipients = _guardianNumbers.join(',');
    final Uri smsUri = Uri.parse('sms:$recipients?body=$body');
    if (await canLaunchUrl(smsUri)) {
      await launchUrl(smsUri);
    }
  }

  Future<void> _triggerSos({bool silent = false}) async {
    setState(() => _sosActive = true);
    await _sendOfflineSmsAlert(silent ? 'Silent SOS' : '1-Tap SOS');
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
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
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

  @override
  Widget build(BuildContext context) {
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
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: _tabIndex == 0 ? _buildSosTab() : _buildSafeTripTab(),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex,
        onDestinationSelected: (i) => setState(() => _tabIndex = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.shield), label: 'SOS'),
          NavigationDestination(icon: Icon(Icons.lock), label: 'Safe Trip'),
        ],
      ),
    );
  }

  Widget _buildSosTab() {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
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
                label: const Text('Call Police (112)'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => _callNumber('181'),
                icon: const Icon(Icons.support_agent),
                label: const Text('Women 181'),
              ),
            ),
          ],
        ),
        if (_sosActive) ...[
          const SizedBox(height: 16),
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
}
