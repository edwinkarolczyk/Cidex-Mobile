import 'dart:async';
import 'dart:convert';
import 'dart:math';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:shared_preferences/shared_preferences.dart';

const kOrange = Color(0xFFFF7A00);
const kGreen = Color(0xFF16A05D);
const kBlue = Color(0xFF1677D2);
const kPurple = Color(0xFF7A48C8);
const kRed = Color(0xFFD43B32);
const kPanel = Color(0xFF171A1F);
const kPanel2 = Color(0xFF20242A);
const kBorder = Color(0xFF2C323A);
const kMuted = Color(0xFF969DA7);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final config = await ApiConfig.load();
  runApp(CidexMobileApp(initialConfig: config));
}

class ApiConfig {
  const ApiConfig({required this.baseUrl, required this.token});

  final String baseUrl;
  final String token;

  static Future<ApiConfig> load() async {
    final prefs = await SharedPreferences.getInstance();
    return ApiConfig(
      baseUrl: prefs.getString('cidex_api_url') ?? 'http://10.0.2.2:8765',
      token: prefs.getString('cidex_api_token') ?? '',
    );
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('cidex_api_url', baseUrl.trim());
    await prefs.setString('cidex_api_token', token.trim());
  }
}

class ApiException implements Exception {
  ApiException(this.message, {this.code = '', this.statusCode = 0});
  final String message;
  final String code;
  final int statusCode;

  @override
  String toString() => message;
}

Map<String, dynamic> wmmMachineNotePayload(String note, String baseRevision) => {
  'note': note,
  'base_revision': baseRevision,
};

String wmmPhotoPayloadKey(String photoSha256, int fileLength) =>
    'photo:$photoSha256:$fileLength';

class CidexApi {
  CidexApi(ApiConfig config)
      : baseUrl = config.baseUrl.trim().replaceFirst(RegExp(r'/+$'), ''),
        token = config.token.trim();

  final String baseUrl;
  final String token;

  static const String _pendingWriteStorageKey = 'wmm_pending_requests_v2';
  static Future<void>? _pendingWriteGate;

  Map<String, String> get headers => {
        'Accept': 'application/json',
        'X-Cidex-Token': token,
      };

  Uri _uri(String path) => Uri.parse('$baseUrl$path');

  String _writeFingerprint(String path, String payloadKey) =>
      '$baseUrl|$path|$payloadKey';

  Future<T> _withPendingWriteLock<T>(Future<T> Function() body) async {
    final previous = _pendingWriteGate;
    final released = Completer<void>();
    final tail = released.future;
    _pendingWriteGate = tail;
    try {
      if (previous != null) await previous;
      return await body();
    } finally {
      // Keep only active writes in the queue, not a completed Future.
      if (identical(_pendingWriteGate, tail)) _pendingWriteGate = null;
      released.complete();
    }
  }

  Future<Map<String, String>> _readPendingWrites(SharedPreferences prefs) async {
    final raw = prefs.getString(_pendingWriteStorageKey) ?? '';
    if (raw.isEmpty) return <String, String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.map(
          (key, value) => MapEntry(key.toString(), value.toString()),
        );
      }
    } catch (_) {
      // Uszkodzonej kolejki nie wolno nadpisywać: grozi to powtórzeniem POST.
    }
    throw ApiException('Nie można odczytać zapisanych operacji WMM. Nie wysłano danych.');
  }

  Future<String> beginWriteRequest(String path, String payloadKey) {
    return _withPendingWriteLock(() async {
      final prefs = await SharedPreferences.getInstance();
      final pending = await _readPendingWrites(prefs);
      final fingerprint = _writeFingerprint(path, payloadKey);
      final existing = pending[fingerprint];
      if (existing != null && existing.isNotEmpty) return existing;

      final random = Random.secure();
      final bytes = List<int>.generate(16, (_) => random.nextInt(256));
      final nonce = bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();
      final requestId = 'wmm-${DateTime.now().microsecondsSinceEpoch}-$nonce';
      pending[fingerprint] = requestId;
      if (!await prefs.setString(_pendingWriteStorageKey, jsonEncode(pending))) {
        throw ApiException('Nie udało się zabezpieczyć operacji na telefonie. Zapis wstrzymany.');
      }
      return requestId;
    });
  }

  Future<void> completeWriteRequest(String path, String payloadKey) {
    return _withPendingWriteLock(() async {
      final prefs = await SharedPreferences.getInstance();
      final pending = await _readPendingWrites(prefs);
      pending.remove(_writeFingerprint(path, payloadKey));
      if (!await prefs.setString(_pendingWriteStorageKey, jsonEncode(pending))) {
        throw ApiException('Zapis w WM potwierdzony, ale nie wyczyszczono kolejki telefonu.');
      }
    });
  }

  Map<String, String> writeHeaders(String requestId) => {
        ...headers,
        'X-WMM-Request-ID': requestId,
      };

  Future<Map<String, dynamic>> _decode(http.Response response) async {
    Map<String, dynamic> payload = {};
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) {
        payload = decoded;
      }
    } catch (_) {
      // Błąd HTTP poniżej poda czytelniejszy komunikat.
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(
        payload['error']?.toString() ??
            'CIDEX API: błąd HTTP ${response.statusCode}.',
        code: (payload['code'] ?? '').toString(),
        statusCode: response.statusCode,
      );
    }
    if (payload['ok'] == false) {
      throw ApiException(payload['error']?.toString() ?? 'Operacja nieudana.');
    }
    return payload;
  }

  Future<Map<String, dynamic>> getJson(String path) async {
    try {
      final response = await http
          .get(_uri(path), headers: headers)
          .timeout(const Duration(seconds: 8));
      return _decode(response);
    } on ApiException {
      rethrow;
    } catch (error) {
      throw ApiException('Brak połączenia z CIDEX API: $error');
    }
  }

  Future<Map<String, dynamic>> postJson(
    String path,
    Map<String, dynamic> body,
  ) async {
    final encodedBody = jsonEncode(body);
    final requestId = await beginWriteRequest(path, encodedBody);
    try {
      final response = await http
          .post(
            _uri(path),
            headers: {
              ...writeHeaders(requestId),
              'Content-Type': 'application/json; charset=utf-8',
            },
            body: encodedBody,
          )
          .timeout(const Duration(seconds: 10));
      final payload = await _decode(response);
      await completeWriteRequest(path, encodedBody);
      return payload;
    } on ApiException catch (error) {
      if (error.code == 'WMM_REVISION_CONFLICT') {
        // API nie wykonało zapisu; następna świadoma próba ma nową rewizję i ID.
        await completeWriteRequest(path, encodedBody);
      }
      rethrow;
    } catch (error) {
      // Przy timeout / zerwaniu Wi-Fi zachowaj request-id. Ponowienie tej samej
      // operacji dostanie ten sam klucz i WM nie wykona zapisu drugi raz.
      throw ApiException('Nie udało się wysłać danych do CIDEX: $error');
    }
  }

  Future<Map<String, dynamic>> info() => getJson('/api/v1/info');

  Future<List<Map<String, dynamic>>> orders() async {
    final payload = await getJson('/api/v1/planista/orders');
    return _items(payload);
  }

  Future<List<Map<String, dynamic>>> machines() async {
    final payload = await getJson('/api/v1/machines');
    return _items(payload);
  }

  Future<Map<String, dynamic>> machine(String id) async {
    final payload = await getJson('/api/v1/machines/${Uri.encodeComponent(id)}');
    return Map<String, dynamic>.from(payload['item'] as Map? ?? const {});
  }

  Future<Map<String, dynamic>> resolveQr(String code) async {
    final uri = _uri('/api/v1/qr/resolve').replace(
      queryParameters: {'code': code},
    );
    try {
      final response = await http
          .get(uri, headers: headers)
          .timeout(const Duration(seconds: 8));
      final payload = await _decode(response);
      return Map<String, dynamic>.from(payload['item'] as Map? ?? const {});
    } on ApiException {
      rethrow;
    } catch (error) {
      throw ApiException('Nie udało się odczytać kodu QR: $error');
    }
  }

  Future<Map<String, dynamic>> setStatus(
    String id,
    String status,
    String note, {
    String baseRevision = '',
  }) async {
    final payload = await postJson(
      '/api/v1/machines/${Uri.encodeComponent(id)}/status',
      {'status': status, 'note': note, if (baseRevision.isNotEmpty) 'base_revision': baseRevision},
    );
    return Map<String, dynamic>.from(payload['item'] as Map? ?? const {});
  }

  Future<Map<String, dynamic>> addNote(
    String id,
    String note, {
    required String baseRevision,
  }) async {
    if (baseRevision.isEmpty) {
      throw ApiException('Odśwież kartę maszyny przed dodaniem uwagi.');
    }
    final payload = await postJson(
      '/api/v1/machines/${Uri.encodeComponent(id)}/note',
      wmmMachineNotePayload(note, baseRevision),
    );
    return Map<String, dynamic>.from(payload['item'] as Map? ?? const {});
  }

  Future<Map<String, dynamic>> uploadPhoto(String id, XFile file) async {
    final path = '/api/v1/machines/${Uri.encodeComponent(id)}/photos';
    // Fingerprint treści nie zależy od tymczasowej ścieżki Androida.
    final fileLength = await file.length();
    final photoSha256 = (await sha256.bind(file.openRead()).first).toString();
    final payloadKey = wmmPhotoPayloadKey(photoSha256, fileLength);
    final requestId = await beginWriteRequest(path, payloadKey);
    try {
      final request = http.MultipartRequest('POST', _uri(path));
      request.headers.addAll({
        ...writeHeaders(requestId),
        'X-WMM-Photo-SHA256': photoSha256,
      });
      request.files.add(await http.MultipartFile.fromPath('photo', file.path));
      final streamed = await request.send().timeout(const Duration(seconds: 25));
      final response = await http.Response.fromStream(streamed);
      final payload = await _decode(response);
      await completeWriteRequest(path, payloadKey);
      return Map<String, dynamic>.from(payload['item'] as Map? ?? const {});
    } on ApiException {
      rethrow;
    } catch (error) {
      throw ApiException('Nie udało się wysłać zdjęcia: $error');
    }
  }

  String photoUrl(String relative) {
    if (relative.startsWith('http://') || relative.startsWith('https://')) {
      return relative;
    }
    return '$baseUrl$relative';
  }

  List<Map<String, dynamic>> _items(Map<String, dynamic> payload) {
    final raw = payload['items'];
    if (raw is! List) return [];
    return raw.whereType<Map>().map(Map<String, dynamic>.from).toList();
  }
}

class CidexMobileApp extends StatelessWidget {
  const CidexMobileApp({super.key, required this.initialConfig});

  final ApiConfig initialConfig;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'CIDEX Mobile',
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF0D0F12),
        colorScheme: ColorScheme.fromSeed(
          seedColor: kOrange,
          brightness: Brightness.dark,
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF111419),
          foregroundColor: Colors.white,
          centerTitle: false,
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: kPanel2,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: const BorderSide(color: kBorder),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: const BorderSide(color: kBorder),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: const BorderSide(color: kOrange, width: 1.4),
          ),
        ),
      ),
      home: HomeScreen(initialConfig: initialConfig),
    );
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.initialConfig});
  final ApiConfig initialConfig;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late ApiConfig config;
  bool busy = false;
  bool connected = false;
  String connectionText = 'Sprawdzanie połączenia...';
  String activeOrders = '—';
  String machinesAttention = '—';
  String lastSync = '—';

  CidexApi get api => CidexApi(config);

  @override
  void initState() {
    super.initState();
    config = widget.initialConfig;
    WidgetsBinding.instance.addPostFrameCallback((_) => refresh());
  }

  Future<void> refresh() async {
    if (busy) return;
    setState(() => busy = true);
    try {
      if (config.token.trim().isEmpty) {
        throw ApiException('Ustaw token z okna CIDEX API.');
      }
      await api.info();
      final results = await Future.wait([api.orders(), api.machines()]);
      final orders = results[0];
      final machines = results[1];
      final active = orders.where((item) {
        final status = (item['status'] ?? '').toString().toLowerCase();
        return !{'zakończone', 'anulowane', 'archiwum'}.contains(status);
      }).length;
      final attention = machines.where((item) {
        final status = (item['status'] ?? '').toString();
        return status == 'warn' || status == 'alert';
      }).length;
      if (!mounted) return;
      setState(() {
        connected = true;
        connectionText = 'Połączono z CIDEX na komputerze';
        activeOrders = '$active';
        machinesAttention = '$attention';
        lastSync = TimeOfDay.now().format(context);
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        connected = false;
        connectionText = error.toString();
      });
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> openSettings() async {
    final updated = await Navigator.of(context).push<ApiConfig>(
      MaterialPageRoute(builder: (_) => SettingsScreen(config: config)),
    );
    if (updated == null) return;
    setState(() => config = updated);
    await refresh();
  }

  void open(Widget page) {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
  }

  void pickMachineFor(String action) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Wybierz maszynę, a następnie użyj „$action”.'),
        behavior: SnackBarBehavior.floating,
      ),
    );
    open(MachinesScreen(api: api));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: refresh,
          color: kOrange,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 28),
            children: [
              BrandHeader(onSettings: openSettings),
              const SizedBox(height: 18),
              ConnectionCard(
                text: connectionText,
                connected: connected,
                busy: busy,
              ),
              const SizedBox(height: 18),
              const Text(
                'Szybkie działania',
                style: TextStyle(fontSize: 21, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 12),
              GridView.count(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                crossAxisCount: 2,
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                childAspectRatio: 1.12,
                children: [
                  ActionTile(
                    color: kOrange,
                    icon: Icons.calendar_month_rounded,
                    title: 'Planista',
                    subtitle: 'Aktualne zlecenia WM',
                    onTap: () => open(PlannerScreen(api: api)),
                  ),
                  ActionTile(
                    color: kGreen,
                    icon: Icons.qr_code_scanner_rounded,
                    title: 'Skanuj QR',
                    subtitle: 'Otwórz maszynę po ID',
                    onTap: () => open(QrScannerScreen(api: api)),
                  ),
                  ActionTile(
                    color: kBlue,
                    icon: Icons.precision_manufacturing_rounded,
                    title: 'Maszyny',
                    subtitle: 'Lista z aktualnego WM',
                    onTap: () => open(MachinesScreen(api: api)),
                  ),
                  ActionTile(
                    color: kPurple,
                    icon: Icons.add_a_photo_rounded,
                    title: 'Dodaj zdjęcie',
                    subtitle: 'Aparat lub galeria',
                    onTap: () => pickMachineFor('Dodaj zdjęcie'),
                  ),
                  ActionTile(
                    color: kRed,
                    icon: Icons.warning_amber_rounded,
                    title: 'Zgłoś awarię',
                    subtitle: 'Maszyna + opis',
                    onTap: () => pickMachineFor('Zgłoś awarię'),
                  ),
                  ActionTile(
                    color: const Color(0xFF4A515A),
                    icon: Icons.refresh_rounded,
                    title: 'Odśwież',
                    subtitle: lastSync == '—' ? 'Synchronizuj z WM' : 'Ostatnio $lastSync',
                    onTap: refresh,
                  ),
                ],
              ),
              const SizedBox(height: 18),
              CurrentValuesCard(
                activeOrders: activeOrders,
                machinesAttention: machinesAttention,
                connected: connected,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class BrandHeader extends StatelessWidget {
  const BrandHeader({super.key, required this.onSettings});
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 54,
          height: 54,
          decoration: BoxDecoration(
            color: kPanel2,
            borderRadius: BorderRadius.circular(17),
            border: Border.all(color: kOrange, width: 1.2),
          ),
          child: const Icon(Icons.build_circle_rounded, color: kOrange, size: 34),
        ),
        const SizedBox(width: 12),
        const Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(text: 'CID', style: TextStyle(color: Colors.white)),
                    TextSpan(text: 'EX', style: TextStyle(color: kOrange)),
                    TextSpan(text: ' Mobile', style: TextStyle(color: Color(0xFFD3D7DC))),
                  ],
                ),
                style: TextStyle(fontSize: 26, fontWeight: FontWeight.w900),
              ),
              SizedBox(height: 2),
              Text('Warsztat pod kontrolą', style: TextStyle(color: kMuted)),
            ],
          ),
        ),
        IconButton.filledTonal(
          tooltip: 'Ustawienia połączenia',
          onPressed: onSettings,
          icon: const Icon(Icons.settings_rounded),
        ),
      ],
    );
  }
}

class ConnectionCard extends StatelessWidget {
  const ConnectionCard({
    super.key,
    required this.text,
    required this.connected,
    required this.busy,
  });

  final String text;
  final bool connected;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final color = busy ? const Color(0xFFFFB020) : (connected ? kGreen : kRed);
    return RoundedCard(
      child: Row(
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('CIDEX API', style: TextStyle(fontWeight: FontWeight.w800)),
                const SizedBox(height: 3),
                Text(text, style: const TextStyle(color: kMuted, fontSize: 12)),
              ],
            ),
          ),
          if (busy)
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2, color: kOrange),
            )
          else
            Icon(Icons.wifi_tethering_rounded, color: color),
        ],
      ),
    );
  }
}

class ActionTile extends StatelessWidget {
  const ActionTile({
    super.key,
    required this.color,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final Color color;
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: color,
      borderRadius: BorderRadius.circular(22),
      child: InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(15),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 34, color: Colors.white),
              const Spacer(),
              Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
              const SizedBox(height: 3),
              Text(
                subtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: Colors.white70),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class CurrentValuesCard extends StatelessWidget {
  const CurrentValuesCard({
    super.key,
    required this.activeOrders,
    required this.machinesAttention,
    required this.connected,
  });

  final String activeOrders;
  final String machinesAttention;
  final bool connected;

  @override
  Widget build(BuildContext context) {
    return RoundedCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Podgląd aktualnych wartości', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
          const SizedBox(height: 12),
          ValueRow(label: 'Aktywne zlecenia', value: activeOrders, valueColor: kOrange),
          ValueRow(label: 'Maszyny wymagające uwagi', value: machinesAttention, valueColor: kRed),
          const ValueRow(label: 'Autor zapisów mobilnych', value: 'Cidex', valueColor: Color(0xFF58B5FF)),
          const SizedBox(height: 8),
          Text(
            connected
                ? 'Wartości pobrano z bieżącego WM_ROOT przez CIDEX API.'
                : 'Brak połączenia. Ustaw adres komputera i token w ustawieniach.',
            style: const TextStyle(fontSize: 12, color: kMuted),
          ),
        ],
      ),
    );
  }
}

class ValueRow extends StatelessWidget {
  const ValueRow({
    super.key,
    required this.label,
    required this.value,
    required this.valueColor,
  });

  final String label;
  final String value;
  final Color valueColor;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(child: Text(label, style: const TextStyle(color: Color(0xFFB9BEC6)))),
          Text(value, style: TextStyle(fontWeight: FontWeight.w900, color: valueColor)),
        ],
      ),
    );
  }
}

class RoundedCard extends StatelessWidget {
  const RoundedCard({super.key, required this.child, this.padding = const EdgeInsets.all(16)});
  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        color: kPanel,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: kBorder),
      ),
      child: child,
    );
  }
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.config});
  final ApiConfig config;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController url;
  late final TextEditingController token;
  bool testing = false;
  String result = '';

  @override
  void initState() {
    super.initState();
    url = TextEditingController(text: widget.config.baseUrl);
    token = TextEditingController(text: widget.config.token);
  }

  @override
  void dispose() {
    url.dispose();
    token.dispose();
    super.dispose();
  }

  ApiConfig current() => ApiConfig(baseUrl: url.text.trim(), token: token.text.trim());

  Future<void> testConnection() async {
    setState(() {
      testing = true;
      result = 'Sprawdzanie...';
    });
    try {
      final payload = await CidexApi(current()).info();
      if (!mounted) return;
      setState(() {
        result = 'Połączono. API ${payload['api_version'] ?? ''}, autor ${payload['author'] ?? 'Cidex'}.';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => result = error.toString());
    } finally {
      if (mounted) setState(() => testing = false);
    }
  }

  Future<void> save() async {
    final value = current();
    if (value.baseUrl.isEmpty || value.token.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Adres API i token są wymagane.')),
      );
      return;
    }
    await value.save();
    if (!mounted) return;
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Połączenie z CIDEX')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const RoundedCard(
            child: Text(
              'Emulator: http://10.0.2.2:8765\nTelefon: wpisz adres LAN pokazany przez run_api.bat / Cidex_Api.exe.\n\nToken skopiuj z okna serwera CIDEX.',
              style: TextStyle(color: Color(0xFFC5CBD2), height: 1.5),
            ),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: url,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'Adres CIDEX API',
              hintText: 'http://10.0.2.2:8765',
              prefixIcon: Icon(Icons.lan_rounded),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: token,
            decoration: const InputDecoration(
              labelText: 'Token CIDEX',
              prefixIcon: Icon(Icons.key_rounded),
            ),
          ),
          const SizedBox(height: 16),
          SizedBox(
            height: 54,
            child: FilledButton.icon(
              onPressed: testing ? null : testConnection,
              icon: testing
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.wifi_find_rounded),
              label: const Text('TESTUJ POŁĄCZENIE', style: TextStyle(fontWeight: FontWeight.w900)),
            ),
          ),
          if (result.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(result, style: const TextStyle(color: kMuted)),
          ],
          const SizedBox(height: 12),
          SizedBox(
            height: 54,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: kOrange),
              onPressed: save,
              icon: const Icon(Icons.save_rounded),
              label: const Text('ZAPISZ', style: TextStyle(fontWeight: FontWeight.w900)),
            ),
          ),
        ],
      ),
    );
  }
}

class PlannerScreen extends StatefulWidget {
  const PlannerScreen({super.key, required this.api});
  final CidexApi api;

  @override
  State<PlannerScreen> createState() => _PlannerScreenState();
}

class _PlannerScreenState extends State<PlannerScreen> {
  List<Map<String, dynamic>> items = [];
  bool busy = true;
  String error = '';

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    setState(() {
      busy = true;
      error = '';
    });
    try {
      final rows = await widget.api.orders();
      if (!mounted) return;
      setState(() => items = rows.reversed.toList());
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Color statusColor(String status) {
    switch (status.toLowerCase()) {
      case 'zakończone':
        return kGreen;
      case 'w trakcie':
        return kBlue;
      case 'wstrzymane':
      case 'anulowane':
        return kRed;
      default:
        return kOrange;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Planista'),
        actions: [IconButton(onPressed: load, icon: const Icon(Icons.refresh_rounded))],
      ),
      body: busy
          ? const Center(child: CircularProgressIndicator(color: kOrange))
          : error.isNotEmpty
              ? ErrorState(message: error, onRetry: load)
              : RefreshIndicator(
                  onRefresh: load,
                  color: kOrange,
                  child: ListView.separated(
                    padding: const EdgeInsets.all(16),
                    itemCount: items.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 10),
                    itemBuilder: (context, index) {
                      final order = items[index];
                      final status = (order['status'] ?? 'nowe').toString();
                      return Material(
                        color: Colors.transparent,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(20),
                          onTap: () async {
                            await Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => PlanistaOrderScreen(
                                  api: widget.api,
                                  initial: order,
                                ),
                              ),
                            );
                            if (mounted) await load();
                          },
                          child: RoundedCard(
                            padding: EdgeInsets.zero,
                            child: Container(
                              padding: const EdgeInsets.all(15),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(20),
                                border: Border(left: BorderSide(color: statusColor(status), width: 5)),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          'Zlec. wew: ${order['zlec_wew'] ?? '—'}',
                                          style: const TextStyle(fontWeight: FontWeight.w900),
                                        ),
                                      ),
                                      StatusPill(text: status, color: statusColor(status)),
                                      const SizedBox(width: 4),
                                      const Icon(Icons.chevron_right_rounded, color: kMuted),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    '${order['produkt'] ?? 'Brak produktu'}',
                                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                                  ),
                                  const SizedBox(height: 7),
                                  Text(
                                    'Warsztatowe: ${order['id'] ?? '—'}  •  Ilość: ${fmtNumber(order['ilosc'])}',
                                    style: const TextStyle(color: Color(0xFFB8BEC6)),
                                  ),
                                  if ((order['termin'] ?? '').toString().isNotEmpty)
                                    Text(
                                      'Termin: ${order['termin']}',
                                      style: const TextStyle(color: kMuted),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
    );
  }
}


List<Map<String, dynamic>> wmmPlanistaSemiproducts(Map<String, dynamic> order) {
  final raw = order['wmm_polprodukty'];
  if (raw is! List) return const [];
  return raw.whereType<Map>().map(Map<String, dynamic>.from).toList();
}

Map<String, dynamic> wmmPlanistaMergeOperationResult(
  Map<String, dynamic> previous,
  Map<String, dynamic> updated,
) {
  final merged = {...previous, ...updated};
  if (updated['wmm_polprodukty'] is! List) return merged;

  const photoKey = 'wmm_polprodukt_jpeg';
  final previousPhotos = <String, String>{};
  for (final semi in wmmPlanistaSemiproducts(previous)) {
    final code = (semi['kod'] ?? '').toString();
    final photo = semi[photoKey];
    if (code.isNotEmpty && photo is String && photo.isNotEmpty) {
      previousPhotos[code] = photo;
    }
  }
  if (previousPhotos.isEmpty) return merged;

  // POST zawiera aktualny postęp, ale nie musi ponownie wysyłać zdjęć z GET.
  final semis = wmmPlanistaSemiproducts(updated);
  for (final semi in semis) {
    final code = (semi['kod'] ?? '').toString();
    final photo = previousPhotos[code];
    if (photo != null && !semi.containsKey(photoKey)) {
      semi[photoKey] = photo;
    }
  }
  merged['wmm_polprodukty'] = semis;
  return merged;
}

List<Map<String, dynamic>> wmmPlanistaOperations(Map<String, dynamic> semi) {
  final raw = semi['operacje'];
  if (raw is! List) return const [];
  return raw.whereType<Map>().map(Map<String, dynamic>.from).toList();
}

List<Map<String, dynamic>> wmmPlanistaParts(Map<String, dynamic> order) {
  final raw = order['partie'];
  if (raw is! List || raw.length < 2 || raw.length > 100) return const [];
  final quantities = <int>[];
  for (final value in raw) {
    final number = num.tryParse('$value');
    if (number == null || !number.isFinite || number <= 0 ||
        number > 1000000000000 || number != number.toInt()) {
      return const [];
    }
    quantities.add(number.toInt());
  }
  if (quantities.fold<int>(0, (a, b) => a + b) != num.tryParse('${order['ilosc']}')) {
    return const [];
  }

  final supplied = order['wmm_partie'];
  return List.generate(quantities.length, (index) {
    if (supplied is List && index < supplied.length && supplied[index] is Map) {
      final item = Map<String, dynamic>.from(supplied[index] as Map);
      if (item['numer'] == index + 1 && item['ilosc'] == quantities[index]) {
        return item;
      }
    }
    // Starszy WM przesyła podział, ale nie rozpisuje ilości półproduktów.
    return <String, dynamic>{'numer': index + 1, 'ilosc': quantities[index]};
  });
}

List<Map<String, dynamic>> wmmPlanistaPartSemis(
  Map<String, dynamic> order,
  Map<String, dynamic> part,
) {
  final quantities = part['polprodukty'];
  if (quantities is! Map) return const [];
  return [
    for (final semi in wmmPlanistaSemiproducts(order))
      if (quantities[semi['kod']] is Map &&
          (num.tryParse('${quantities[semi['kod']]['potrzeba']}') ?? 0) > 0)
        {...semi, ...Map<String, dynamic>.from(quantities[semi['kod']] as Map)},
  ];
}

bool wmmPlanistaOperationCompleted(Map<String, dynamic> operation) =>
    operation['wykonana'] == true;

String wmmMmWithMeters(dynamic value) {
  final mm = double.tryParse((value ?? 0).toString()) ?? 0;
  final meters = mm / 1000.0;
  return '${fmtNumber(mm)} mm (${fmtNumber(meters)} m)';
}

class PlanistaOrderScreen extends StatefulWidget {
  const PlanistaOrderScreen({
    super.key,
    required this.api,
    required this.initial,
    this.initialPart,
  });

  final CidexApi api;
  final Map<String, dynamic> initial;
  final int? initialPart;

  @override
  State<PlanistaOrderScreen> createState() => _PlanistaOrderScreenState();
}

class _PlanistaOrderScreenState extends State<PlanistaOrderScreen> {
  late Map<String, dynamic> order;
  bool busy = true;
  bool actionBusy = false;
  String error = '';
  final Set<String> collapsedSemis = <String>{};
  int selectedPart = 0;
  int? pendingQrPart;

  @override
  void initState() {
    super.initState();
    order = Map<String, dynamic>.from(widget.initial);
    pendingQrPart = widget.initialPart;
    load();
  }

  String get orderId => (order['id'] ?? widget.initial['id'] ?? '').toString();

  Color statusColor(String status) {
    switch (status.toLowerCase()) {
      case 'zakończone':
        return kGreen;
      case 'w trakcie':
      case 'w przygotowaniu':
        return kBlue;
      case 'wstrzymane':
      case 'anulowane':
        return kRed;
      default:
        return kOrange;
    }
  }

  Future<void> load() async {
    if (orderId.isEmpty) {
      setState(() {
        busy = false;
        error = 'Brak numeru zlecenia warsztatowego.';
      });
      return;
    }
    setState(() {
      busy = true;
      error = '';
    });
    try {
      final fresh = await widget.api.orderDetail(orderId);
      if (!mounted) return;
      setState(() {
        order = fresh;
        final partCount = wmmPlanistaParts(fresh).length;
        final scanned = pendingQrPart;
        pendingQrPart = null;
        if (scanned != null) {
          if (scanned < 1 || scanned > partCount) {
            selectedPart = 0;
            error = 'Partia $scanned z kodu QR nie występuje w aktualnym planie. Sprawdź najnowszą kartę.';
          } else {
            selectedPart = scanned;
          }
        } else if (selectedPart > partCount) {
          selectedPart = 0;
        }
      });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> completeOperation(
    Map<String, dynamic> semi,
    Map<String, dynamic> operation,
  ) async {
    if (actionBusy || operation['dostepna'] != true ||
        wmmPlanistaOperationCompleted(operation)) {
      return;
    }
    if (selectedPart == 0 && wmmPlanistaParts(order).isNotEmpty) {
      return;
    }
    final partNumber = selectedPart > 0 ? selectedPart : null;
    final semiCode = (semi['kod'] ?? '').toString();
    final operationName = (operation['nazwa'] ?? '').toString();
    final target = fmtNumber(operation['do_wykonania']);
    if (semiCode.isEmpty || operationName.isEmpty) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Potwierdź wykonanie'),
        content: Text(
          '${partNumber == null ? "" : "Partia $partNumber · "}'
          'Oznaczyć operację „$operationName” jako wykonaną dla $target szt.?\n\n'
          'Zapisu nie można cofnąć z telefonu.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Anuluj'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('ODHACZ'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => actionBusy = true);
    try {
      final updated = await widget.api.completePlanistaOperation(
        orderId: orderId,
        semiproductCode: semiCode,
        operation: operationName,
        baseRevision: (order['wmm_revision'] ?? '').toString(),
        partNumber: partNumber,
      );
      if (!mounted) return;
      setState(() {
        order = wmmPlanistaMergeOperationResult(order, updated);
        if (selectedPart > wmmPlanistaParts(order).length) selectedPart = 0;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(partNumber == null
              ? 'Zapisano w WM: $operationName — wykonane.'
              : 'Partia $partNumber: $operationName — wykonane.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } on ApiException catch (e) {
      if (e.code == 'WMM_REVISION_CONFLICT') {
        await load();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Zlecenie zmieniło się w WM. Odświeżono dane — sprawdź i odhacz ponownie.',
              ),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString()), behavior: SnackBarBehavior.floating),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString()), behavior: SnackBarBehavior.floating),
        );
      }
    } finally {
      if (mounted) setState(() => actionBusy = false);
    }
  }

  Future<void> showHistory() async {
    final raw = order['historia'];
    final history = raw is List
        ? raw.whereType<Map>().map(Map<String, dynamic>.from).toList().reversed.toList()
        : <Map<String, dynamic>>[];

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: kPanel,
      builder: (sheetContext) => SafeArea(
        child: FractionallySizedBox(
          heightFactor: 0.82,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Historia zlecenia',
                        style: TextStyle(fontSize: 21, fontWeight: FontWeight.w900),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(sheetContext),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                Text(
                  'Zlecenie $orderId',
                  style: const TextStyle(color: kMuted),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: history.isEmpty
                      ? const Center(
                          child: Text(
                            'Brak wpisów w historii zlecenia.',
                            style: TextStyle(color: kMuted),
                          ),
                        )
                      : ListView.separated(
                          itemCount: history.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 8),
                          itemBuilder: (_, index) {
                            final row = history[index];
                            final whenRaw = (row['kiedy'] ?? '').toString();
                            final when = whenRaw
                                .replaceFirst('T', ' ')
                                .replaceFirst('Z', '');
                            final who = (row['kto'] ?? 'system').toString();
                            final what = (row['co'] ?? '').toString();
                            return Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: kPanel2,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: kBorder),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    what.isEmpty ? 'Zmiana zlecenia' : what,
                                    style: const TextStyle(fontWeight: FontWeight.w800),
                                  ),
                                  const SizedBox(height: 5),
                                  Text(
                                    '${when.isEmpty ? '—' : when}  •  $who',
                                    style: const TextStyle(color: kMuted, fontSize: 12),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget? orderPicture(Object? encoded, {required String label}) {
    if (encoded is! String || encoded.isEmpty || encoded.length > 87400) return null;
    try {
      final bytes = base64Decode(encoded);
      return Semantics(
        label: '$label. Stuknij, aby powiększyć.',
        child: InkWell(
          onTap: () => showDialog<void>(
            context: context,
            builder: (dialog) => Dialog(
              child: InteractiveViewer(
                child: Image.memory(bytes, fit: BoxFit.contain,
                    errorBuilder: (context, error, stackTrace) => const Icon(Icons.broken_image_outlined)),
              ),
            ),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(9),
            child: Image.memory(bytes, width: 58, height: 48, fit: BoxFit.contain,
                errorBuilder: (context, error, stackTrace) => const SizedBox.shrink()),
          ),
        ),
      );
    } on FormatException catch (_) {
      return null;
    }
  }

  Widget semiCard(Map<String, dynamic> semi, {required bool expanded}) {
    final byPart = selectedPart > 0;
    final operations = wmmPlanistaOperations(semi);
    final partBlock = semi['blokada_operacji']?.toString();
    final ready = !byPart || (order['wmm_odhaczanie_partii'] == true && semi['operacje'] is List && partBlock == null);
    final wholePreview = !byPart && wmmPlanistaParts(order).isNotEmpty;
    final toMake = double.tryParse((semi['do_wykonania'] ?? 0).toString()) ?? 0;
    final materialPlan = semi['aktualny_plan_do_wykonania'];
    final remaining = double.tryParse((semi['pozostalo'] ?? 0).toString()) ?? 0;
    final material = Map<String, dynamic>.from(semi['surowiec'] as Map? ?? const {});
    final rawCode = (material['kod'] ?? '').toString();
    final rawName = (material['nazwa'] ?? '').toString();
    final rawUnit = (material['jednostka'] ?? '').toString();
    final rawPerPiece = double.tryParse((material['ilosc_na_szt'] ?? 0).toString()) ?? 0;
    final bladeMm = double.tryParse((material['grubosc_pily_tasmy_mm'] ?? 0).toString()) ?? 0;
    final cutMm = double.tryParse((material['do_odciecia_na_szt_mm'] ?? 0).toString()) ?? 0;
    final barMm = double.tryParse((material['dlugosc_sztangi_mm'] ?? 0).toString()) ?? 0;
    final barsNeeded = material['sztangi_potrzebne'];
    final code = (semi['kod'] ?? semi['nazwa'] ?? '').toString();
    final picture = orderPicture(
      semi['wmm_polprodukt_jpeg'],
      label: 'Zdjęcie półproduktu: ${semi['nazwa'] ?? code}',
    );

    Widget details() {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Potrzeba: ${fmtNumber(semi['potrzeba'])}  •  '
            'Z magazynu: ${fmtNumber(semi['z_magazynu'])}  •  '
            'Do wykonania: ${fmtNumber(semi['do_wykonania'])}',
            style: const TextStyle(color: Color(0xFFC4CAD1)),
          ),
          if (byPart && materialPlan != null &&
              fmtNumber(materialPlan) != fmtNumber(semi['do_wykonania']))
            Text('W aktualnym planie materiałowym: ${fmtNumber(materialPlan)} szt.',
                style: const TextStyle(color: kMuted)),
          if (!byPart)
            Text(
              'Wykonano: ${fmtNumber(semi['wykonano'])}  •  '
              'Pozostało: ${fmtNumber(semi['pozostalo'])}',
              style: const TextStyle(color: kMuted),
            ),
          if (rawCode.isNotEmpty || rawName.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: kPanel2,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: kBorder),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Dane do cięcia', style: TextStyle(fontWeight: FontWeight.w900)),
                  const SizedBox(height: 6),
                  Text('Surowiec: ${rawName.isNotEmpty ? rawName : rawCode}${rawCode.isNotEmpty && rawName.isNotEmpty ? ' [$rawCode]' : ''}'),
                  if (rawPerPiece > 0)
                    Text(
                      rawUnit.toLowerCase() == 'mm'
                          ? 'Długość 1 sztuki: ${wmmMmWithMeters(rawPerPiece)}'
                          : 'Ilość na 1 sztukę: ${fmtNumber(rawPerPiece)} $rawUnit',
                    ),
                  if (bladeMm > 0) Text('Grubość piły/taśmy: ${fmtNumber(bladeMm)} mm'),
                  if (cutMm > 0)
                    Text(
                      'Do odcięcia: ${fmtNumber(rawPerPiece)} mm + ${fmtNumber(bladeMm)} mm = ${wmmMmWithMeters(cutMm)} / szt.',
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                  if (barMm > 0) Text('Standardowa sztanga: ${wmmMmWithMeters(barMm)}'),
                  if (!byPart && barsNeeded != null && barMm > 0)
                    Text('Potrzeba sztang dla tego surowca w zleceniu: ${fmtNumber(barsNeeded)}'),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          if (toMake <= 0)
            const Text(
              'Półprodukt pobierany z Magazynu — brak operacji do wykonania.',
              style: TextStyle(color: kGreen, fontWeight: FontWeight.w700),
            )
          else if (operations.isEmpty)
            const Text(
              'Brak przypisanych operacji technologicznych.',
              style: TextStyle(color: kMuted),
            )
          else ...[
            const Text('Operacje', style: TextStyle(fontWeight: FontWeight.w900)),
            if (byPart && partBlock != null) Text(partBlock, style: const TextStyle(color: kMuted)),
            const SizedBox(height: 5),
            ...operations.map((operation) {
              final done = wmmPlanistaOperationCompleted(operation);
              final available = operation['dostepna'] == true;
              final name = (operation['nazwa'] ?? '').toString();
              if (byPart && !ready) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 7),
                  child: Row(
                    children: [
                      Expanded(child: Text(name)),
                      Text('${fmtNumber(semi['do_wykonania'])} szt.'),
                    ],
                  ),
                );
              }
              return Container(
                margin: const EdgeInsets.only(top: 6),
                decoration: BoxDecoration(
                  color: done ? kGreen.withValues(alpha: 0.09) : kPanel2,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: done ? kGreen : kBorder),
                ),
                child: Material(
                  type: MaterialType.transparency,
                  child: CheckboxListTile(
                    value: done,
                    onChanged: wholePreview || done || !available || actionBusy
                        ? null
                        : (value) {
                            if (value == true) completeOperation(semi, operation);
                          },
                    activeColor: kGreen,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(
                      name,
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        decoration: done ? TextDecoration.lineThrough : null,
                      ),
                    ),
                    subtitle: Text(
                      done
                          ? 'Wykonano ${fmtNumber(operation['wykonano'])} / ${fmtNumber(operation['do_wykonania'])}'
                          : wholePreview
                              ? 'Wykonano ${fmtNumber(operation['wykonano'])} / ${fmtNumber(operation['do_wykonania'])}'
                              : available
                              ? 'Do wykonania: ${fmtNumber(operation['do_wykonania'])}'
                              : 'Najpierw zakończ poprzednią operację',
                      style: TextStyle(color: done ? kGreen : kMuted),
                    ),
                  ),
                ),
              );
            }),
          ],
        ],
      );
    }

    return RoundedCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (picture != null) ...[picture, const SizedBox(width: 8)],
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () {
                    if (code.isEmpty) return;
                    setState(() {
                      if (collapsedSemis.contains(code)) {
                        collapsedSemis.remove(code);
                      } else {
                        collapsedSemis.add(code);
                      }
                    });
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${semi['nazwa'] ?? semi['kod'] ?? 'Półprodukt'}',
                                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                              ),
                              const SizedBox(height: 3),
                              Text('${semi['kod'] ?? '—'}', style: const TextStyle(color: kMuted, fontSize: 12)),
                            ],
                          ),
                        ),
                        Icon(
                          expanded ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded,
                          color: kMuted,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            byPart
                ? 'Plan operacji partii: ${fmtNumber(semi['do_wykonania'])} szt.'
                : 'Wykonano: ${fmtNumber(semi['wykonano'])}  •  Pozostało: ${fmtNumber(semi['pozostalo'])}',
            style: TextStyle(
              color: !byPart && remaining <= 0 ? kGreen : kMuted,
              fontWeight: remaining <= 0 ? FontWeight.w800 : FontWeight.normal,
            ),
          ),
          if (!expanded)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                !byPart && remaining <= 0 ? '✓ Wykonane — stuknij nagłówek, aby rozwinąć' : 'Stuknij nagłówek, aby rozwinąć',
                style: TextStyle(color: !byPart && remaining <= 0 ? kGreen : kMuted, fontWeight: FontWeight.w700),
              ),
            ),
          if (expanded) ...[
            const SizedBox(height: 8),
            details(),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final status = (order['status'] ?? 'nowe').toString();
    final parts = wmmPlanistaParts(order);
    final part = selectedPart > 0 && selectedPart <= parts.length ? parts[selectedPart - 1] : null;
    final semis = part == null ? wmmPlanistaSemiproducts(order) : wmmPlanistaPartSemis(order, part);
    final picture = orderPicture(
      order['wmm_produkt_jpeg'],
      label: 'Zdjęcie produktu',
    );
    return Scaffold(
      appBar: AppBar(
        title: Text('Zlecenie $orderId'),
        actions: [
          IconButton(
            tooltip: 'Historia zlecenia',
            onPressed: busy ? null : showHistory,
            icon: const Icon(Icons.history_rounded),
          ),
          IconButton(
            tooltip: 'Odśwież',
            onPressed: actionBusy ? null : load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: Stack(
        children: [
          RefreshIndicator(
            onRefresh: load,
            color: kOrange,
            child: busy
                ? ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: const [
                      SizedBox(height: 220),
                      Center(child: CircularProgressIndicator(color: kOrange)),
                    ],
                  )
                : error.isNotEmpty
                    ? ListView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.all(16),
                        children: [ErrorState(message: error, onRetry: load)],
                      )
                    : ListView(
                        padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
                        children: [
                          RoundedCard(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        '${order['wmm_produkt_nazwa'] ?? order['produkt'] ?? 'Brak produktu'}',
                                        style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w900),
                                      ),
                                    ),
                                    if (picture != null) ...[picture, const SizedBox(width: 8)],
                                    StatusPill(text: status, color: statusColor(status)),
                                  ],
                                ),
                                const SizedBox(height: 12),
                                Text('Zlec. wew: ${order['zlec_wew'] ?? '—'}'),
                                Text('Warsztatowe: ${order['id'] ?? '—'}'),
                                Text(part == null
                                    ? 'Ilość: ${fmtNumber(order['ilosc'])}'
                                    : 'Partia $selectedPart/${parts.length}: ${fmtNumber(part['ilosc'])} szt.'),
                                if (parts.isNotEmpty) ...[
                                  const SizedBox(height: 8),
                                  DropdownButton<int>(
                                    key: const ValueKey('wmm_part_picker'),
                                    isExpanded: true,
                                    value: part == null ? 0 : selectedPart,
                                    items: [
                                      const DropdownMenuItem(value: 0, child: Text('Całe zlecenie')),
                                      for (var index = 0; index < parts.length; index++)
                                        DropdownMenuItem(
                                          value: index + 1,
                                          child: Text('Partia ${index + 1}/${parts.length} · '
                                              '${fmtNumber(parts[index]['ilosc'])} szt.'),
                                        ),
                                    ],
                                    onChanged: actionBusy ? null : (value) => setState(() => selectedPart = value ?? 0),
                                  ),
                                  Text(
                                    part == null
                                        ? 'Podsumowanie. Wybierz partię, żeby odhaczyć operacje.'
                                        : order['wmm_odhaczanie_partii'] == true
                                            ? 'Odhaczasz tylko tę partię.'
                                            : 'Podgląd partii. Do odhaczania zaktualizuj WM na komputerze do 1.2.0.',
                                    style: const TextStyle(color: kMuted),
                                  ),
                                ],
                                if ((order['termin'] ?? '').toString().isNotEmpty)
                                  Text('Termin: ${order['termin']}'),
                              ],
                            ),
                          ),
                          const SizedBox(height: 14),
                          const Text(
                            'Półprodukty i czynności',
                            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
                          ),
                          const SizedBox(height: 10),
                          if (semis.isEmpty)
                            RoundedCard(
                              child: Text(
                                part == null
                                    ? 'Brak półproduktów w tym zleceniu.'
                                    : part['polprodukty'] is Map
                                        ? 'Brak półproduktów w aktualnym planie tej partii.'
                                        : 'Zaktualizuj WM na komputerze do 1.1.6 lub nowszego, aby zobaczyć operacje partii.',
                                style: const TextStyle(color: kMuted),
                              ),
                            )
                          else ...[
                            ...(() {
                              final active = <Map<String, dynamic>>[];
                              final done = <Map<String, dynamic>>[];
                              for (final semi in semis) {
                                final remaining = double.tryParse((semi['pozostalo'] ?? 0).toString()) ?? 0;
                                (part == null && remaining <= 0 ? done : active).add(semi);
                              }
                              return [
                                ...active.expand(
                                  (semi) => [
                                    semiCard(
                                      semi,
                                      expanded: !collapsedSemis.contains(
                                        (semi['kod'] ?? semi['nazwa'] ?? '').toString(),
                                      ),
                                    ),
                                    const SizedBox(height: 10),
                                  ],
                                ),
                                if (done.isNotEmpty) ...[
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
                                    child: Row(
                                      children: [
                                        const Expanded(child: Divider(color: kGreen)),
                                        const SizedBox(width: 10),
                                        const Text(
                                          '✓ WYKONANE',
                                          style: TextStyle(color: kGreen, fontWeight: FontWeight.w900),
                                        ),
                                        const SizedBox(width: 10),
                                        const Expanded(child: Divider(color: kGreen)),
                                      ],
                                    ),
                                  ),
                                  ...done.expand(
                                    (semi) => [
                                      semiCard(
                                        semi,
                                        expanded: !collapsedSemis.contains(
                                          (semi['kod'] ?? semi['nazwa'] ?? '').toString(),
                                        ),
                                      ),
                                      const SizedBox(height: 10),
                                    ],
                                  ),
                                ],
                              ];
                            })(),
                          ],
                        ],
                      ),
          ),
          if (actionBusy)
            Positioned.fill(
              child: ColoredBox(
                color: Colors.black38,
                child: const Center(child: CircularProgressIndicator(color: kOrange)),
              ),
            ),
        ],
      ),
    );
  }
}

class MachinesScreen extends StatefulWidget {
  const MachinesScreen({super.key, required this.api});
  final CidexApi api;

  @override
  State<MachinesScreen> createState() => _MachinesScreenState();
}

class _MachinesScreenState extends State<MachinesScreen> {
  final search = TextEditingController();
  List<Map<String, dynamic>> items = [];
  bool busy = true;
  String error = '';

  @override
  void initState() {
    super.initState();
    load();
    search.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  Future<void> load() async {
    setState(() {
      busy = true;
      error = '';
    });
    try {
      final rows = await widget.api.machines();
      if (!mounted) return;
      setState(() => items = rows);
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  List<Map<String, dynamic>> get visible {
    final q = search.text.trim().toLowerCase();
    if (q.isEmpty) return items;
    return items.where((item) {
      return ['id', 'nr_ewid', 'nazwa', 'typ', 'hala', 'lokalizacja']
          .map((key) => (item[key] ?? '').toString().toLowerCase())
          .any((value) => value.contains(q));
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final rows = visible;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Maszyny'),
        actions: [IconButton(onPressed: load, icon: const Icon(Icons.refresh_rounded))],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
            child: TextField(
              controller: search,
              decoration: const InputDecoration(
                hintText: 'Szukaj ID, nazwy, typu, hali...',
                prefixIcon: Icon(Icons.search_rounded),
              ),
            ),
          ),
          Expanded(
            child: busy
                ? const Center(child: CircularProgressIndicator(color: kOrange))
                : error.isNotEmpty
                    ? ErrorState(message: error, onRetry: load)
                    : RefreshIndicator(
                        onRefresh: load,
                        color: kOrange,
                        child: ListView.separated(
                          padding: const EdgeInsets.all(16),
                          itemCount: rows.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 10),
                          itemBuilder: (context, index) {
                            final item = rows[index];
                            final color = machineStatusColor((item['status'] ?? '').toString());
                            return Material(
                              color: kPanel,
                              borderRadius: BorderRadius.circular(20),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(20),
                                onTap: () async {
                                  await Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (_) => MachineScreen(
                                        api: widget.api,
                                        machineId: (item['id'] ?? '').toString(),
                                      ),
                                    ),
                                  );
                                  load();
                                },
                                child: Container(
                                  padding: const EdgeInsets.all(15),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(20),
                                    border: Border.all(color: kBorder),
                                  ),
                                  child: Row(
                                    children: [
                                      Container(
                                        width: 48,
                                        height: 48,
                                        decoration: BoxDecoration(
                                          color: color.withValues(alpha: 0.16),
                                          borderRadius: BorderRadius.circular(15),
                                        ),
                                        child: Icon(Icons.precision_manufacturing_rounded, color: color),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              '${item['id'] ?? '—'} — ${item['nazwa'] ?? ''}',
                                              style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16),
                                            ),
                                            const SizedBox(height: 4),
                                            Text(
                                              '${item['typ'] ?? '—'} • Hala ${item['hala'] ?? '—'}',
                                              style: const TextStyle(color: kMuted),
                                            ),
                                          ],
                                        ),
                                      ),
                                      StatusPill(text: '${item['status_label'] ?? item['status'] ?? '—'}', color: color),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
          ),
        ],
      ),
    );
  }
}

class QrScannerScreen extends StatefulWidget {
  const QrScannerScreen({super.key, required this.api});
  final CidexApi api;

  @override
  State<QrScannerScreen> createState() => _QrScannerScreenState();
}

class _QrScannerScreenState extends State<QrScannerScreen> {
  final controller = MobileScannerController();
  final manual = TextEditingController(text: 'CIDEX:MACHINE:42');
  bool resolving = false;
  bool scanned = false;
  String error = '';

  @override
  void dispose() {
    controller.dispose();
    manual.dispose();
    super.dispose();
  }

  Future<void> resolve(String code) async {
    if (resolving || code.trim().isEmpty) return;
    setState(() {
      resolving = true;
      error = '';
    });
    try {
      final item = await widget.api.resolveQr(code.trim());
      if (!mounted) return;
      final id = (item['id'] ?? '').toString();
      if (id.isEmpty) throw ApiException('QR nie zawiera poprawnego ID maszyny.');
      await controller.stop();
      if (!mounted) return;
      await Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => MachineScreen(api: widget.api, machineId: id)),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        error = e.toString();
        scanned = false;
      });
      await controller.start();
    } finally {
      if (mounted) setState(() => resolving = false);
    }
  }

  void onDetect(BarcodeCapture capture) {
    if (scanned || resolving || capture.barcodes.isEmpty) return;
    final value = capture.barcodes.first.rawValue;
    if (value == null || value.trim().isEmpty) return;
    scanned = true;
    resolve(value);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Skanuj QR maszyny')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          AspectRatio(
            aspectRatio: 1,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(24),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  MobileScanner(controller: controller, onDetect: onDetect),
                  IgnorePointer(
                    child: Container(
                      margin: const EdgeInsets.all(46),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(color: kOrange, width: 3),
                      ),
                    ),
                  ),
                  if (resolving)
                    Container(
                      color: Colors.black54,
                      child: const Center(child: CircularProgressIndicator(color: kOrange)),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          const Text(
            'Skieruj aparat na kod QR naklejony na maszynie.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Color(0xFFC4CAD1), fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 16),
          const Divider(color: kBorder),
          const SizedBox(height: 10),
          const Text('Test w emulatorze / ręczne ID', style: TextStyle(fontWeight: FontWeight.w800)),
          const SizedBox(height: 10),
          TextField(
            controller: manual,
            decoration: const InputDecoration(
              labelText: 'ID lub treść QR',
              prefixIcon: Icon(Icons.qr_code_2_rounded),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 54,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: kGreen),
              onPressed: resolving ? null : () => resolve(manual.text),
              icon: const Icon(Icons.open_in_new_rounded),
              label: const Text('OTWÓRZ MASZYNĘ', style: TextStyle(fontWeight: FontWeight.w900)),
            ),
          ),
          if (error.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(error, style: const TextStyle(color: kRed)),
          ],
        ],
      ),
    );
  }
}

class MachineScreen extends StatefulWidget {
  const MachineScreen({super.key, required this.api, required this.machineId});
  final CidexApi api;
  final String machineId;

  @override
  State<MachineScreen> createState() => _MachineScreenState();
}

class _MachineScreenState extends State<MachineScreen> {
  final picker = ImagePicker();
  Map<String, dynamic> machine = {};
  bool busy = true;
  bool actionBusy = false;
  String error = '';

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    setState(() {
      busy = true;
      error = '';
    });
    try {
      final item = await widget.api.machine(widget.machineId);
      if (!mounted) return;
      setState(() => machine = item);
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void snack(String text) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), behavior: SnackBarBehavior.floating),
    );
  }

  Future<String?> askText(String title, String hint, {bool required = true}) async {
    final controller = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          minLines: 2,
          maxLines: 5,
          decoration: InputDecoration(hintText: hint),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Anuluj')),
          FilledButton(
            onPressed: () {
              final value = controller.text.trim();
              if (required && value.isEmpty) return;
              Navigator.pop(dialogContext, value);
            },
            child: const Text('Zapisz'),
          ),
        ],
      ),
    );
    controller.dispose();
    return result;
  }

  Future<void> setStatus(String status) async {
    final label = wmmMachineStatusLabel(status);
    final requiresNote = status != 'ok';
    final note = await askText(
      status == 'warn' ? 'Zgłoś awarię' : label,
      requiresNote ? 'Krótko opisz powód...' : 'Opcjonalna uwaga',
      required: requiresNote,
    );
    if (note == null) return;
    await runAction(() => widget.api.setStatus(
      widget.machineId, status, note,
      baseRevision: (machine['wmm_revision'] ?? '').toString(),
    ), 'Status zapisany w WM.');
  }

  Future<void> addNote() async {
    final note = await askText('Dodaj uwagę', 'Wpisz uwagę do maszyny...');
    if (note == null) return;
    await runAction(
      () => widget.api.addNote(
        widget.machineId,
        note,
        baseRevision: (machine['wmm_revision'] ?? '').toString(),
      ),
      'Uwaga dodana w WM.',
    );
  }

  Future<void> choosePhoto() async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.photo_camera_rounded, color: kPurple),
                title: const Text('Zrób zdjęcie aparatem'),
                onTap: () => Navigator.pop(sheetContext, ImageSource.camera),
              ),
              ListTile(
                leading: const Icon(Icons.photo_library_rounded, color: kBlue),
                title: const Text('Wybierz z galerii'),
                onTap: () => Navigator.pop(sheetContext, ImageSource.gallery),
              ),
            ],
          ),
        ),
      ),
    );
    if (source == null) return;
    final file = await picker.pickImage(
      source: source,
      imageQuality: 85,
      maxWidth: 1920,
    );
    if (file == null) return;
    await runAction(() => widget.api.uploadPhoto(widget.machineId, file), 'Zdjęcie zapisane przy maszynie.');
  }

  Future<void> runAction(
    Future<Map<String, dynamic>> Function() operation,
    String success,
  ) async {
    if (actionBusy) return;
    setState(() => actionBusy = true);
    try {
      final item = await operation();
      if (!mounted) return;
      setState(() => machine = item);
      snack(success);
    } on ApiException catch (e) {
      if (e.code == 'WMM_REVISION_CONFLICT') {
        await load();
        if (mounted) snack('Dane maszyny zmienił inny użytkownik. Odświeżono kartę — sprawdź dane i wykonaj operację ponownie.');
      } else {
        if (mounted) snack(e.toString());
      }
    } catch (e) {
      if (mounted) snack(e.toString());
    } finally {
      if (mounted) setState(() => actionBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (busy) {
      return Scaffold(
        appBar: AppBar(title: Text('Maszyna ${widget.machineId}')),
        body: const Center(child: CircularProgressIndicator(color: kOrange)),
      );
    }
    if (error.isNotEmpty) {
      return Scaffold(
        appBar: AppBar(title: Text('Maszyna ${widget.machineId}')),
        body: ErrorState(message: error, onRetry: load),
      );
    }

    final status = (machine['status'] ?? '').toString();
    final color = machineStatusColor(status);
    final current = Map<String, dynamic>.from(machine['status_current'] as Map? ?? const {});
    final photos = (machine['photos'] as List? ?? const []).whereType<Map>().map(Map<String, dynamic>.from).toList();

    return Scaffold(
      appBar: AppBar(
        title: Text('Maszyna ${machine['id'] ?? widget.machineId}'),
        actions: [IconButton(onPressed: load, icon: const Icon(Icons.refresh_rounded))],
      ),
      body: Stack(
        children: [
          RefreshIndicator(
            onRefresh: load,
            color: kOrange,
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                RoundedCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 60,
                            height: 60,
                            decoration: BoxDecoration(
                              color: color.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(18),
                            ),
                            child: Icon(Icons.precision_manufacturing_rounded, color: color, size: 34),
                          ),
                          const SizedBox(width: 13),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${machine['nazwa'] ?? 'Maszyna'}',
                                  style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w900),
                                ),
                                const SizedBox(height: 3),
                                Text('${machine['typ'] ?? '—'}', style: const TextStyle(color: kMuted)),
                              ],
                            ),
                          ),
                          StatusPill(text: '${machine['status_label'] ?? status}', color: color),
                        ],
                      ),
                      const SizedBox(height: 16),
                      InfoRow(icon: Icons.tag_rounded, label: 'Nr ewid.', value: '${machine['nr_ewid'] ?? machine['id'] ?? '—'}'),
                      InfoRow(icon: Icons.factory_rounded, label: 'Hala', value: '${machine['hala'] ?? '—'}'),
                      InfoRow(
                        icon: Icons.location_on_rounded,
                        label: 'Lokalizacja',
                        value: (machine['lokalizacja'] ?? '').toString().isEmpty ? '—' : '${machine['lokalizacja']}',
                      ),
                      InfoRow(
                        icon: Icons.event_available_rounded,
                        label: 'Najbliższy przegląd',
                        value: (machine['next_review'] ?? '').toString().isEmpty ? '—' : '${machine['next_review']}',
                      ),
                      if ((current['note'] ?? '').toString().trim().isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(13),
                          decoration: BoxDecoration(
                            color: kPanel2,
                            borderRadius: BorderRadius.circular(15),
                          ),
                          child: Text(
                            '${current['note']}',
                            style: const TextStyle(color: Color(0xFFD3D7DD), height: 1.35),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                GridView.count(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  crossAxisCount: 2,
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                  childAspectRatio: 1.45,
                  children: [
                    MachineActionButton(color: kPurple, icon: Icons.add_a_photo_rounded, text: 'Dodaj zdjęcie', onTap: choosePhoto),
                    MachineActionButton(color: kRed, icon: Icons.warning_amber_rounded, text: 'Zgłoś awarię', onTap: () => setStatus('warn')),
                    MachineActionButton(color: kBlue, icon: Icons.note_add_rounded, text: 'Dodaj uwagę', onTap: addNote),
                    MachineActionButton(color: kOrange, icon: Icons.build_circle_rounded, text: 'Serwis / przegląd', onTap: () => setStatus('alert')),
                  ],
                ),
                if (status != 'ok') ...[
                  const SizedBox(height: 10),
                  SizedBox(
                    height: 52,
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        await runAction(
                          () => widget.api.setStatus(widget.machineId, 'ok', ''),
                          'Maszyna oznaczona jako sprawna.',
                        );
                      },
                      icon: const Icon(Icons.check_circle_rounded, color: kGreen),
                      label: const Text('OZNACZ JAKO SPRAWNĄ'),
                    ),
                  ),
                ],
                const SizedBox(height: 18),
                Row(
                  children: [
                    const Expanded(
                      child: Text('Ostatnie zdjęcia', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
                    ),
                    Text('${photos.length}', style: const TextStyle(color: kMuted)),
                  ],
                ),
                const SizedBox(height: 10),
                if (photos.isEmpty)
                  const RoundedCard(
                    child: Text('Brak zdjęć przy bieżących zdarzeniach tej maszyny.', style: TextStyle(color: kMuted)),
                  )
                else
                  GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 2,
                      mainAxisSpacing: 10,
                      crossAxisSpacing: 10,
                      childAspectRatio: 1.15,
                    ),
                    itemCount: photos.length,
                    itemBuilder: (context, index) {
                      final photo = photos[index];
                      final url = widget.api.photoUrl((photo['url'] ?? '').toString());
                      return ClipRRect(
                        borderRadius: BorderRadius.circular(18),
                        child: Container(
                          color: kPanel2,
                          child: Image.network(
                            url,
                            headers: widget.api.headers,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) => const Center(child: Icon(Icons.broken_image_rounded, color: kMuted)),
                          ),
                        ),
                      );
                    },
                  ),
                const SizedBox(height: 12),
                const Text(
                  'Zapisy wykonane z telefonu używają autora „Cidex”.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: kMuted, fontSize: 12),
                ),
              ],
            ),
          ),
          if (actionBusy)
            Positioned.fill(
              child: ColoredBox(
                color: Colors.black45,
                child: const Center(child: CircularProgressIndicator(color: kOrange)),
              ),
            ),
        ],
      ),
    );
  }
}

class MachineActionButton extends StatelessWidget {
  const MachineActionButton({
    super.key,
    required this.color,
    required this.icon,
    required this.text,
    required this.onTap,
  });

  final Color color;
  final IconData icon;
  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: color,
      borderRadius: BorderRadius.circular(19),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(19),
        child: Padding(
          padding: const EdgeInsets.all(13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: Colors.white, size: 28),
              const SizedBox(height: 8),
              Text(text, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14)),
            ],
          ),
        ),
      ),
    );
  }
}

class StatusPill extends StatelessWidget {
  const StatusPill({super.key, required this.text, required this.color});
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.8)),
      ),
      child: Text(
        text,
        style: TextStyle(color: color, fontWeight: FontWeight.w800, fontSize: 11),
      ),
    );
  }
}

class InfoRow extends StatelessWidget {
  const InfoRow({super.key, required this.icon, required this.label, required this.value});
  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Icon(icon, size: 18, color: kMuted),
          const SizedBox(width: 8),
          Expanded(child: Text(label, style: const TextStyle(color: kMuted))),
          Flexible(child: Text(value, textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w700))),
        ],
      ),
    );
  }
}

class ErrorState extends StatelessWidget {
  const ErrorState({super.key, required this.message, required this.onRetry});
  final String message;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_rounded, size: 60, color: kRed),
            const SizedBox(height: 14),
            Text(message, textAlign: TextAlign.center, style: const TextStyle(color: Color(0xFFC6CCD3))),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('SPRÓBUJ PONOWNIE'),
            ),
          ],
        ),
      ),
    );
  }
}

Color machineStatusColor(String status) {
  switch (status.toLowerCase()) {
    case 'ok':
    case 'sprawna':
      return kGreen;
    case 'alert':
    case 'serwis / przegląd':
      return kOrange;
    case 'warn':
    case 'awaria':
      return kRed;
    default:
      return kBlue;
  }
}

String fmtNumber(dynamic value) {
  if (value is num && value == value.roundToDouble()) return value.toInt().toString();
  return '${value ?? '—'}';
}
