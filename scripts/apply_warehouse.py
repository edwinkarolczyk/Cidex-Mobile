from __future__ import annotations

from pathlib import Path
import re


APP_VERSION = "0.5.16"

OLD_HOME_TILE = r'''                  ActionTile(
                    color: kOrange,
                    icon: Icons.inventory_2_rounded,
                    title: 'Magazyn',
                    subtitle: 'Podgląd stanów',
                    onTap: () => open(
                      WmmSimpleListScreen(
                        title: 'Magazyn',
                        icon: Icons.inventory_2_rounded,
                        loader: api.warehouse,
                        primaryKeys: const ['nazwa', 'name', 'id', 'kod'],
                        secondaryKeys: const ['ilosc', 'stan', 'lokalizacja'],
                      ),
                    ),
                  ),
'''

NEW_HOME_TILE = r'''                  ActionTile(
                    color: kOrange,
                    icon: Icons.inventory_2_rounded,
                    title: 'Magazyn',
                    subtitle: 'Stany i przyjęcia materiału',
                    onTap: () {
                      final arguments = ModalRoute.of(context)?.settings.arguments;
                      final user = arguments is Map ? arguments['wmm_user'] : null;
                      final role = user is Map ? user['role']?.toString().trim().toLowerCase() : null;
                      open(WarehouseScreen(api: api, canCorrect: role == 'brygadzista'));
                    },
                  ),
'''

WAREHOUSE_API_OLD = r'''  Future<List<Map<String, dynamic>>> warehouse() async {
    final payload = await getJson('/api/v1/warehouse');
    return _items(payload);
  }
}
'''

WAREHOUSE_API_NEW = r'''  Future<List<Map<String, dynamic>>> warehouse() async {
    final payload = await getJson('/api/v1/warehouse');
    return _items(payload);
  }

  Future<Map<String, dynamic>> warehouseChecks() =>
      getJson('/api/v1/warehouse/checks');

  Future<void> confirmWarehouseCheck(String id, String revision) async {
    final path = '/api/v1/warehouse/${Uri.encodeComponent(id)}/confirm-check';
    final identityPath = '$path#check';
    final identity = jsonEncode({'revision': revision});
    final requestId = await beginWriteRequest(identityPath, identity);
    try {
      await postJson(path, {'revision': revision, 'request_id': requestId});
      await completeWriteRequest(identityPath, identity);
    } on ApiException catch (error) {
      if (error.statusCode == 409) {
        await completeWriteRequest(identityPath, identity);
      }
      rethrow;
    }
  }

  Future<Map<String, dynamic>> adjustWarehouse(
    String id,
    double stock,
    double expectedStock,
    String reason, {
    List<Map<String, int>>? bars,
  }) async {
    final action = bars == null ? 'adjust' : 'adjust-bars';
    final path = '/api/v1/warehouse/${Uri.encodeComponent(id)}/$action';
    final correction = <String, dynamic>{
      'stock': stock,
      'expected_stock': expectedStock,
      'reason': reason,
      if (bars != null) 'bars': bars,
    };
    final identityPath = '$path#correction';
    final identityBody = jsonEncode(correction);
    final requestId = await beginWriteRequest(identityPath, identityBody);
    try {
      final result = await postJson(path, {...correction, 'request_id': requestId});
      await completeWriteRequest(identityPath, identityBody);
      return Map<String, dynamic>.from(result['item'] as Map);
    } on ApiException catch (error) {
      if (error.statusCode == 409) {
        await completeWriteRequest(identityPath, identityBody);
      }
      rethrow;
    }
  }

  Future<Map<String, dynamic>> receiveWarehouse(
    String id,
    num qty, {
    String document = '',
    String supplier = '',
    String note = '',
  }) async {
    final payload = await postJson(
      '/api/v1/warehouse/${Uri.encodeComponent(id)}/receive',
      {
        'qty': qty,
        'document': document,
        'supplier': supplier,
        'note': note,
      },
    );
    return Map<String, dynamic>.from(payload['item'] as Map? ?? const {});
  }
}
'''

WAREHOUSE_UI = r'''
String wmmWarehouseItemId(Map<String, dynamic> item) =>
    (item['id'] ?? item['kod'] ?? item['symbol'] ?? '').toString().trim();

String wmmWarehouseName(Map<String, dynamic> item) =>
    (item['nazwa'] ?? item['name'] ?? wmmWarehouseItemId(item)).toString().trim();

String wmmWarehouseUnit(Map<String, dynamic> item) =>
    (item['jednostka'] ?? item['unit'] ?? '').toString().trim();

String wmmWarehouseLocation(Map<String, dynamic> item) =>
    (item['lokalizacja'] ?? item['miejsce'] ?? '').toString().trim();

double wmmWarehouseStock(Map<String, dynamic> item) {
  final value = item['stan'] ?? item['ilosc'] ?? 0;
  if (value is num) return value.toDouble();
  return double.tryParse(value.toString().replaceAll(',', '.')) ?? 0;
}

List<Map<String, dynamic>> wmmWarehouseReceipts(Map<String, dynamic> item) {
  final raw = item['receipts'];
  if (raw is! List) return const [];
  return raw.whereType<Map>().map(Map<String, dynamic>.from).toList();
}

double? wmmWarehouseActualQuantity(String text) {
  final parsed = double.tryParse(text.trim().replaceAll(',', '.'));
  return parsed != null && parsed.isFinite && parsed >= 0 ? parsed : null;
}

List<Map<String, dynamic>> wmmWarehouseCorrections(Map<String, dynamic> item) {
  final rows = item['corrections'];
  if (rows is! List) return const [];
  final result = rows.whereType<Map>().map(Map<String, dynamic>.from).toList();
  result.sort((a, b) => (b['ts'] ?? '').toString().compareTo((a['ts'] ?? '').toString()));
  return result;
}

Map<String, int>? wmmStocktakeBarRow(String countText, String metresText) {
  final count = int.tryParse(countText.trim());
  final parts = RegExp(r'^([0-9]{1,4})(?:[.,]([0-9]{1,3}))?$')
      .firstMatch(metresText.trim());
  if (count == null || count < 0 || count > 1000000 || parts == null) return null;
  final mm = int.parse(parts.group(1)!) * 1000 +
      int.parse((parts.group(2) ?? '').padRight(3, '0'));
  if (mm <= 0 || mm > 1000000) return null;
  return {'count': count, 'length_mm': mm};
}

String wmmStocktakeBarsLabel(Object? bars) {
  if (bars is! List) return '';
  return bars.whereType<Map>().where((row) =>
      row['count'] is int && row['length_mm'] is int).map((row) =>
      "${row['count']} × ${wmmWarehouseDisplayAmount(row['length_mm'] as int, 'mm')}"
  ).join('  +  ');
}

class _WmmStocktakeInput {
  String count = '';
  String metres = '';
}

bool wmmWarehouseIsMillimetres(String unit) => unit.trim().toLowerCase() == 'mm';

String wmmWarehouseDisplayAmount(num value, String unit) {
  if (wmmWarehouseIsMillimetres(unit)) {
    final metres = (value / 1000).toStringAsFixed(6)
        .replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
    return "${metres.replaceAll('.', ',')} m";
  }
  return "${wmmWarehouseNumber(value)}${unit.isEmpty ? '' : ' $unit'}";
}

double? wmmWarehouseParseDisplayAmount(String text, String unit) {
  final value = wmmWarehouseActualQuantity(text);
  if (value == null) return null;
  final stored = wmmWarehouseIsMillimetres(unit) ? value * 1000 : value;
  return stored.isFinite ? stored : null;
}

String wmmWarehouseCorrectionRange(Map<String, dynamic> entry, String unit) {
  String display(Object? value) {
    final number = double.tryParse(value.toString().replaceAll(',', '.'));
    return number != null && number.isFinite ? wmmWarehouseDisplayAmount(number, unit) : '—';
  }
  return "${display(entry['stan_przed'])} → ${display(entry['stan_po'])}";
}

String wmmWarehouseStockLabel(Map<String, dynamic> item) {
  final stock = wmmWarehouseStock(item);
  final unit = wmmWarehouseUnit(item);
  final amount = wmmWarehouseDisplayAmount(stock, unit);
  if (!wmmWarehouseIsMillimetres(unit) || !stock.isFinite || stock < 0) return amount;
  if (stock == 0) return '0 sztang ($amount)';

  final corrections = wmmWarehouseCorrections(item);
  if (corrections.isNotEmpty) {
    final snapshot = corrections.first;
    final rows = snapshot['bars'];
    final at = DateTime.tryParse(snapshot['ts']?.toString() ?? '');
    final receipts = wmmWarehouseReceipts(item);
    final noLaterReceipt = receipts.every((row) {
      final time = DateTime.tryParse((row['ts'] ?? row['timestamp'] ?? '').toString());
      return time != null && at != null && time.isBefore(at);
    });
    if (rows is List && rows.isNotEmpty &&
        snapshot['stan_po'] == stock && noLaterReceipt &&
        rows.every((row) => row is Map && row['count'] is int && row['length_mm'] is int)) {
      final bars = rows.cast<Map>();
      final total = bars.fold<int>(0, (sum, row) => sum + (row['count'] as int) * (row['length_mm'] as int));
      if (total == stock) {
        final count = bars.fold<int>(0, (sum, row) => sum + (row['count'] as int));
        return '$count ${wmmBarCountUnit(count)} ($amount)';
      }
    }
  }

  final rawLength = item['dlugosc_sztangi_mm'] ?? item['dlugosc'] ?? item['długość'];
  final length = double.tryParse(rawLength.toString().replaceAll(',', '.'));
  if (length == null || !length.isFinite || length <= 0) return amount;
  final equivalent = stock / length;
  if (!equivalent.isFinite) return amount;
  if (equivalent < 1) return '<1 sztangi ($amount)';
  final barCount = wmmWarehouseNumber(equivalent).replaceAll('.', ',');
  final label = equivalent % 1 == 0 ? wmmBarCountUnit(equivalent.toInt()) : 'sztangi';
  return '≈$barCount $label ($amount)';
}

String wmmBarCountUnit(int count) {
  if (count == 1) return 'sztanga';
  final last = count % 10, lastTwo = count % 100;
  return last >= 2 && last <= 4 && (lastTwo < 12 || lastTwo > 14) ? 'sztangi' : 'sztang';
}

String wmmWarehouseNumber(num value) {
  final number = value.toDouble();
  if (number == number.roundToDouble()) return number.toInt().toString();
  return number.toStringAsFixed(3).replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
}

bool wmmCanReviewStock(BuildContext context) {
  final arguments = ModalRoute.of(context)?.settings.arguments;
  final user = arguments is Map ? arguments['wmm_user'] : null;
  return user is Map && user['role']?.toString().trim().toLowerCase() == 'brygadzista';
}

List<Map<String, dynamic>> wmmStockCheckRows(Map<String, dynamic> data) {
  final raw = data['items'];
  if (raw is! List) return [];
  final rows = raw.whereType<Map>().map(Map<String, dynamic>.from).toList();
  rows.sort((a, b) {
    final priority = (b['priority'] == true ? 1 : 0) - (a['priority'] == true ? 1 : 0);
    return priority != 0 ? priority : (a['nazwa'] ?? '').toString().compareTo((b['nazwa'] ?? '').toString());
  });
  return rows;
}

String wmmStockCheckDate(Object? value) {
  final parsed = DateTime.tryParse(value?.toString() ?? '');
  if (parsed == null) return 'brak danych';
  final local = parsed.toLocal();
  return '${local.day.toString().padLeft(2, '0')}.${local.month.toString().padLeft(2, '0')}.${local.year}';
}

class WmmStockChecksShortcut extends StatefulWidget {
  const WmmStockChecksShortcut({super.key, required this.api});
  final WmApi api;

  @override
  State<WmmStockChecksShortcut> createState() => _WmmStockChecksShortcutState();
}

class _WmmStockChecksShortcutState extends State<WmmStockChecksShortcut> {
  late Future<Map<String, dynamic>> snapshot;

  @override
  void initState() {
    super.initState();
    snapshot = widget.api.warehouseChecks();
  }

  @override
  void didUpdateWidget(covariant WmmStockChecksShortcut oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.api.baseUrl != oldWidget.api.baseUrl || widget.api.token != oldWidget.api.token) {
      snapshot = widget.api.warehouseChecks();
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Map<String, dynamic>>(
    future: snapshot,
    builder: (context, result) {
      if (!result.hasData) return const SizedBox.shrink();
      final rows = wmmStockCheckRows(result.data!);
      if (rows.isEmpty) return const SizedBox.shrink();
      final priority = rows.where((row) => row['priority'] == true).length;
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Card(
          child: ListTile(
            dense: true,
            leading: Icon(Icons.fact_check_outlined, color: priority > 0 ? kRed : kOrange),
            title: Text('Kontrola stanu: ${rows.length}'),
            subtitle: Text(priority > 0 ? 'Pilne: $priority' : 'Surowce do przeliczenia'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () async {
              await Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => WmmStockChecksScreen(api: widget.api),
              ));
              if (mounted) setState(() => snapshot = widget.api.warehouseChecks());
            },
          ),
        ),
      );
    },
  );
}

class WmmStockChecksScreen extends StatefulWidget {
  const WmmStockChecksScreen({super.key, required this.api});
  final WmApi api;

  @override
  State<WmmStockChecksScreen> createState() => _WmmStockChecksScreenState();
}

class _WmmStockChecksScreenState extends State<WmmStockChecksScreen> {
  List<Map<String, dynamic>> rows = [];
  bool busy = true;
  String notice = '';
  int? days;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load({String message = ''}) async {
    if (!mounted) return;
    setState(() { busy = true; notice = message; });
    try {
      final result = await widget.api.warehouseChecks();
      if (!mounted) return;
      setState(() {
        rows = wmmStockCheckRows(result);
        days = (result['days'] as num?)?.toInt();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        rows = [];
        days = null;
        final unavailable = e is ApiException && (e.statusCode == 404 || e.statusCode == 405 || e.statusCode == 501);
        notice = unavailable ? 'Ta wersja WM nie obsługuje przypomnień o kontroli.' : 'Nie udało się odczytać listy: $e';
      });
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _confirm(Map<String, dynamic> row) async {
    final id = wmmWarehouseItemId(row);
    final revision = (row['revision'] ?? '').toString();
    if (busy || id.isEmpty || revision.isEmpty) return;
    final result = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Potwierdź przeliczenie'),
        content: Text('Czy stan faktyczny „${wmmWarehouseName(row)}” jest zgodny z WM: ${wmmWarehouseDisplayAmount(wmmWarehouseStock(row), wmmWarehouseUnit(row))}? Potwierdzenie nie zmienia ilości.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Anuluj')),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Tak, stan zgodny')),
        ],
      ),
    );
    if (!mounted || result != true) return;
    setState(() { busy = true; notice = ''; });
    try {
      await widget.api.confirmWarehouseCheck(id, revision);
      await load(message: 'Zapisano kontrolę stanu.');
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.statusCode == 409) {
        await load(message: 'Dane zmieniły się w WM. Sprawdź odświeżony stan przed ponownym potwierdzeniem.');
      } else {
        setState(() => notice = 'Nie potwierdzono zapisu. Odśwież listę i sprawdź stan. $e');
      }
    } catch (e) {
      if (mounted) setState(() => notice = 'Nie potwierdzono zapisu. Odśwież listę i sprawdź stan.');
    } finally {
      if (mounted && busy) setState(() => busy = false);
    }
  }

  Future<void> _openItem(Map<String, dynamic> row) async {
    if (busy) return;
    setState(() { busy = true; notice = ''; });
    try {
      final id = wmmWarehouseItemId(row);
      final current = await widget.api.warehouse();
      if (!mounted) return;
      for (final item in current) {
        if (wmmWarehouseItemId(item) == id) {
          await Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => WarehouseItemScreen(api: widget.api, initial: item, canCorrect: true),
          ));
          await load();
          return;
        }
      }
      await load(message: 'Surowca nie ma już w Magazynie WM.');
    } catch (e) {
      if (mounted) setState(() => notice = 'Nie otwarto kartoteki: $e');
    } finally {
      if (mounted && busy) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final priority = rows.where((row) => row['priority'] == true).length;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Kontrola stanu'),
        actions: [IconButton(onPressed: busy ? null : () => load(), icon: const Icon(Icons.refresh), tooltip: 'Odśwież')],
      ),
      body: RefreshIndicator(
        onRefresh: () async { if (!busy) await load(); },
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(14),
          children: [
            if (busy) const LinearProgressIndicator(),
            if (notice.isNotEmpty) Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(notice)),
            if (days == 0) const Text('Przypomnienia są wyłączone w ustawieniach WM.'),
            if (days != null && days! > 0)
              Text('Do przeliczenia: ${rows.length} · Pilne: $priority · Próg: $days dni'),
            for (final row in rows)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('${wmmWarehouseItemId(row)} · ${wmmWarehouseName(row)}'
                        '${(row['rozmiar'] ?? '').toString().isEmpty ? '' : " · ${row['rozmiar']}"}',
                        style: const TextStyle(fontWeight: FontWeight.w900)),
                      if (row['priority'] == true) const Text('Pilne', style: TextStyle(color: kRed)),
                      Text('Na stanie: ${wmmWarehouseStockLabel(row)}'),
                      Text('Ostatnia zmiana: ${wmmStockCheckDate(row['last_change'])}'),
                      Text('Ostatnia kontrola: ${wmmStockCheckDate(row['last_verified'])}'),
                      if (row['age_days'] is num) Text('Od zmiany lub kontroli: ${row['age_days']} dni'),
                      Wrap(
                        spacing: 8,
                        children: [
                          FilledButton(
                            onPressed: busy || (row['revision'] ?? '').toString().isEmpty ? null : () => _confirm(row),
                            child: const Text('Stan zgodny'),
                          ),
                          OutlinedButton(onPressed: busy ? null : () => _openItem(row), child: const Text('Otwórz korektę')),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class WarehouseScreen extends StatefulWidget {
  const WarehouseScreen({super.key, required this.api, this.canCorrect = false});

  final bool canCorrect;

  final WmApi api;

  @override
  State<WarehouseScreen> createState() => _WarehouseScreenState();
}

class _WarehouseScreenState extends State<WarehouseScreen> {
  final search = TextEditingController();
  List<Map<String, dynamic>> items = [];
  bool busy = true;
  String error = '';

  @override
  void initState() {
    super.initState();
    search.addListener(_onSearch);
    load();
  }

  void _onSearch() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    search.removeListener(_onSearch);
    search.dispose();
    super.dispose();
  }

  Future<void> load() async {
    if (mounted) {
      setState(() {
        busy = true;
        error = '';
      });
    }
    try {
      final rows = await widget.api.warehouse();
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
    final rows = items.where((item) {
      if (q.isEmpty) return true;
      return [
        'id',
        'kod',
        'symbol',
        'nazwa',
        'name',
        'rodzaj',
        'typ',
        'rozmiar',
        'lokalizacja',
        'miejsce',
        'jednostka',
      ].map((key) => (item[key] ?? '').toString().toLowerCase()).any((value) => value.contains(q));
    }).map(Map<String, dynamic>.from).toList();
    rows.sort((a, b) => wmmWarehouseName(a).toLowerCase().compareTo(wmmWarehouseName(b).toLowerCase()));
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final rows = visible;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Magazyn'),
        actions: [
          if (widget.canCorrect)
            IconButton(
              tooltip: 'Kontrola stanu',
              icon: const Icon(Icons.fact_check_outlined),
              onPressed: () async {
                await Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => WmmStockChecksScreen(api: widget.api),
                ));
                if (mounted) await load();
              },
            ),
          IconButton(onPressed: busy ? null : load, tooltip: 'Odśwież', icon: const Icon(Icons.refresh_rounded)),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
            child: Column(
              children: [
                TextField(
                  controller: search,
                  decoration: const InputDecoration(
                    hintText: 'Szukaj kodu, nazwy, rozmiaru, lokalizacji...',
                    prefixIcon: Icon(Icons.search_rounded),
                  ),
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
          Expanded(
            child: busy
                ? const Center(child: CircularProgressIndicator(color: kOrange))
                : error.isNotEmpty
                    ? ErrorState(message: error, onRetry: load)
                    : rows.isEmpty
                        ? const Center(child: Text('Brak pozycji magazynowych.', style: TextStyle(color: kMuted)))
                        : RefreshIndicator(
                            onRefresh: load,
                            color: kOrange,
                            child: ListView.separated(
                              padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
                              itemCount: rows.length,
                              separatorBuilder: (_, __) => const SizedBox(height: 10),
                              itemBuilder: (context, index) {
                                final item = rows[index];
                                final id = wmmWarehouseItemId(item);
                                final name = wmmWarehouseName(item);
                                final location = wmmWarehouseLocation(item);
                                final size = (item['rozmiar'] ?? '').toString().trim();
                                return Material(
                                  color: kPanel,
                                  borderRadius: BorderRadius.circular(20),
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(20),
                                    onTap: id.isEmpty
                                        ? null
                                        : () async {
                                            await Navigator.of(context).push(
                                              MaterialPageRoute(
                                                builder: (_) => WarehouseItemScreen(api: widget.api, initial: item, canCorrect: widget.canCorrect),
                                              ),
                                            );
                                            await load();
                                          },
                                    child: Padding(
                                      padding: const EdgeInsets.all(15),
                                      child: Row(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Container(
                                            width: 46,
                                            height: 46,
                                            decoration: BoxDecoration(
                                              color: kOrange.withValues(alpha: 0.12),
                                              borderRadius: BorderRadius.circular(14),
                                            ),
                                            child: const Icon(Icons.inventory_2_rounded, color: kOrange),
                                          ),
                                          const SizedBox(width: 12),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Text(name.isEmpty ? id : name, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
                                                const SizedBox(height: 3),
                                                Text(
                                                  [id, if (size.isNotEmpty && !name.toLowerCase().contains(size.toLowerCase())) size]
                                                      .where((value) => value.isNotEmpty).join(' • '),
                                                  style: const TextStyle(color: kMuted, fontSize: 12),
                                                ),
                                                const SizedBox(height: 8),
                                                Text(
                                                  'Stan: ${wmmWarehouseStockLabel(item)}',
                                                  style: const TextStyle(color: kGreen, fontWeight: FontWeight.w900, fontSize: 15),
                                                ),
                                                if (location.isNotEmpty) ...[
                                                  const SizedBox(height: 3),
                                                  Text('Lokalizacja: $location', style: const TextStyle(color: Color(0xFFD3D7DC))),
                                                ],
                                              ],
                                            ),
                                          ),
                                          const Icon(Icons.chevron_right_rounded, color: kMuted),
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

class WarehouseItemScreen extends StatefulWidget {
  const WarehouseItemScreen({super.key, required this.api, required this.initial, this.canCorrect = false});

  final bool canCorrect;

  final WmApi api;
  final Map<String, dynamic> initial;

  @override
  State<WarehouseItemScreen> createState() => _WarehouseItemScreenState();
}

class _WarehouseItemScreenState extends State<WarehouseItemScreen> {
  late Map<String, dynamic> item;
  bool actionBusy = false;
  String error = '';

  String get id => wmmWarehouseItemId(item);

  @override
  void initState() {
    super.initState();
    item = Map<String, dynamic>.from(widget.initial);
  }

  Future<void> refresh() async {
    try {
      final rows = await widget.api.warehouse();
      final currentId = id.toLowerCase();
      final found = rows.where((row) => wmmWarehouseItemId(row).toLowerCase() == currentId).toList();
      if (!mounted) return;
      if (found.isEmpty) {
        setState(() => error = 'Pozycja nie istnieje już w Magazynie WM.');
        return;
      }
      setState(() {
        item = Map<String, dynamic>.from(found.first);
        error = '';
      });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  Future<void> adjust() async {
    if (actionBusy || !widget.canCorrect || item['can_adjust_stock'] != true) return;
    final itemId = id;
    final before = wmmWarehouseStock(item);
    final unit = wmmWarehouseUnit(item);
    final reserved = item['reserved_stock'];
    final canCountBars = item['can_adjust_bars'] == true && wmmWarehouseIsMillimetres(unit);
    var barMode = canCountBars;
    String measured = '';
    final rawLength = item['dlugosc_sztangi_mm'] ?? item['dlugosc'] ?? item['długość'];
    final catalogLength = double.tryParse(rawLength.toString().replaceAll(',', '.'));
    final rows = <_WmmStocktakeInput>[
      _WmmStocktakeInput()..metres = catalogLength != null && catalogLength.isFinite &&
              catalogLength > 0 && catalogLength <= 1000000
          ? wmmWarehouseNumber(catalogLength / 1000).replaceAll('.', ',')
          : '',
    ];
    List<Map<String, int>>? bars;
    double? counted;
    void readBars() {
      final parsed = rows.map((row) => wmmStocktakeBarRow(row.count, row.metres)).toList();
      final valid = parsed.whereType<Map<String, int>>().toList();
      final total = valid.fold<int>(0, (sum, row) => sum + row['count']! * row['length_mm']!);
      bars = valid.length != rows.length || total > 1000000000 ||
          (valid.length > 1 && valid.any((row) => row['count'] == 0)) ? null : valid;
      counted = bars == null ? null : total.toDouble();
    }

    String reason = '';
    bool settlementChecked = false;
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) {
          final after = counted;
          final difference = after == null ? null : after - before;
          return AlertDialog(
            title: const Text('Wpisz stan po przeliczeniu'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${wmmWarehouseName(item)} • $itemId'),
                  Text('Aktualny stan: ${wmmWarehouseDisplayAmount(before, unit)}'),
                  if (canCountBars) ...[
                    const SizedBox(height: 8),
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(value: true, label: Text('Sztangi')),
                        ButtonSegment(value: false, label: Text('Metry')),
                      ],
                      selected: {barMode},
                      onSelectionChanged: (choice) => update(() {
                        barMode = choice.single;
                        settlementChecked = false;
                        if (barMode) {
                          readBars();
                        } else {
                          bars = null;
                          counted = wmmWarehouseParseDisplayAmount(measured, unit);
                        }
                      }),
                    ),
                  ],
                  if (barMode) ...[
                    const SizedBox(height: 8),
                    for (final (index, row) in rows.indexed)
                      Padding(
                        key: ObjectKey(row),
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(children: [
                          Expanded(child: TextFormField(
                            key: ValueKey('warehouse-bar-count-$index'),
                            initialValue: row.count,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: 'Sztangi'),
                            onChanged: (value) => update(() {
                              row.count = value;
                              readBars();
                              settlementChecked = false;
                            }),
                          )),
                          const SizedBox(width: 8),
                          Expanded(child: TextFormField(
                            key: ValueKey('warehouse-bar-length-$index'),
                            initialValue: row.metres,
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            decoration: const InputDecoration(labelText: 'Długość', suffixText: 'm'),
                            onChanged: (value) => update(() {
                              row.metres = value;
                              readBars();
                              settlementChecked = false;
                            }),
                          )),
                          if (rows.length > 1)
                            IconButton(
                              tooltip: 'Usuń długość',
                              icon: const Icon(Icons.remove_circle_outline),
                              onPressed: () => update(() {
                                rows.remove(row);
                                readBars();
                                settlementChecked = false;
                              }),
                            ),
                        ]),
                      ),
                    TextButton.icon(
                      onPressed: rows.length >= 30 ? null : () => update(() {
                        rows.add(_WmmStocktakeInput());
                        readBars();
                        settlementChecked = false;
                      }),
                      icon: const Icon(Icons.add),
                      label: const Text('Dodaj inną długość'),
                    ),
                    if (bars != null)
                      Text('${wmmStocktakeBarsLabel(bars)} = ${wmmWarehouseDisplayAmount(after!, unit)}'),
                  ] else
                  TextFormField(
                    key: const ValueKey('warehouse-actual-stock'),
                    initialValue: measured,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(labelText: 'Stan faktyczny', suffixText: wmmWarehouseIsMillimetres(unit) ? 'm' : unit),
                    onChanged: (value) => update(() {
                      measured = value;
                      counted = wmmWarehouseParseDisplayAmount(value, unit);
                      settlementChecked = false;
                    }),
                  ),
                  TextField(
                    decoration: const InputDecoration(labelText: 'Powód korekty'),
                    maxLength: 300,
                    onChanged: (value) => update(() => reason = value.trim()),
                  ),
                  if (after != null && difference != null)
                    Text(
                      '${wmmWarehouseDisplayAmount(before, unit)} → ${wmmWarehouseDisplayAmount(after, unit)} '
                      '(korekta ${difference > 0 ? '+' : ''}${wmmWarehouseDisplayAmount(difference, unit)})',
                    ),
                  if (after != null && reserved is num && reserved > after)
                    Text(
                      'Do rezerwacji zabraknie ${wmmWarehouseDisplayAmount(reserved - after, unit)}.',
                      style: const TextStyle(color: kRed),
                    ),
                  const Text('Korekta nie zmienia rezerwacji zleceń.'),
                  if (after != null && after < before) ...[
                    const Text(
                      'Jeśli zużycie ujęte w spisie czeka w WM na rozliczenie, '
                      'anuluj korektę, rozlicz je i odśwież stan. '
                      'Inaczej materiał może zostać odjęty drugi raz.',
                    ),
                    CheckboxListTile(
                      key: const ValueKey('warehouse-settlement-checked'),
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: settlementChecked,
                      title: const Text('Sprawdzono rozliczenie zużycia ujętego w spisie'),
                      onChanged: (value) => update(() => settlementChecked = value == true),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Anuluj')),
              FilledButton(
                onPressed: after == null || (!barMode && after == before) || reason.isEmpty ||
                    (after < before && !settlementChecked)
                    ? null
                    : () => Navigator.pop(dialogContext, true),
                child: const Text('Zapisz korektę'),
              ),
            ],
          );
        },
      ),
    );
    final after = counted;
    if (!mounted || approved != true || after == null) return;
    setState(() {
      actionBusy = true;
      error = '';
    });
    try {
      final updated = await widget.api.adjustWarehouse(itemId, after, before, reason, bars: bars);
      if (!mounted) return;
      setState(() => item = updated);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Zapisano korektę stanu.')));
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.statusCode == 409) {
        await refresh();
        if (mounted) {
          setState(() => error = 'Stan zmienił się w WM. Sprawdź aktualną ilość przed ponowieniem korekty.');
        }
      } else {
        setState(() => error = e.toString());
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error)));
      }
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => actionBusy = false);
    }
  }

  Future<Map<String, String>?> _askReceipt() async {
    final qty = TextEditingController();
    final document = TextEditingController();
    final supplier = TextEditingController();
    final note = TextEditingController();
    final unit = wmmWarehouseUnit(item);
    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Row(
          children: [
            Expanded(child: Text('Przyjmij materiał')),
            WmmHelpIcon(
              text: 'Przyjęcie zwiększa wyłącznie stan istniejącego surowca. Kod, nazwa, rozmiar i jednostka pozostają bez zmian.',
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${wmmWarehouseName(item)} • $id', style: const TextStyle(fontWeight: FontWeight.w900)),
              const SizedBox(height: 4),
              Text(
                'Aktualny stan: ${wmmWarehouseDisplayAmount(wmmWarehouseStock(item), unit)}',
                style: const TextStyle(color: kGreen, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: qty,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: 'Ilość przyjęta',
                  suffixText: unit.isEmpty ? null : unit,
                  prefixIcon: const Icon(Icons.add_circle_outline_rounded),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: document,
                decoration: const InputDecoration(
                  labelText: 'Dokument / nr dostawy (opcjonalnie)',
                  prefixIcon: Icon(Icons.description_outlined),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: supplier,
                decoration: const InputDecoration(
                  labelText: 'Dostawca (opcjonalnie)',
                  prefixIcon: Icon(Icons.local_shipping_outlined),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: note,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: 'Uwaga (opcjonalnie)',
                  prefixIcon: Icon(Icons.notes_rounded),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  const Icon(Icons.lock_outline_rounded, size: 17, color: kMuted),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Jednostka: ${unit.isEmpty ? 'z WM' : unit} — nie można jej tutaj zmienić.',
                      style: const TextStyle(color: kMuted, fontSize: 12),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Anuluj')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kOrange),
            onPressed: () {
              final parsed = double.tryParse(qty.text.trim().replaceAll(',', '.'));
              if (parsed == null || parsed <= 0) {
                ScaffoldMessenger.of(dialogContext).showSnackBar(
                  const SnackBar(content: Text('Podaj ilość większą od zera.')),
                );
                return;
              }
              Navigator.pop(dialogContext, {
                'qty': qty.text.trim(),
                'document': document.text.trim(),
                'supplier': supplier.text.trim(),
                'note': note.text.trim(),
              });
            },
            child: const Text('DALEJ', style: TextStyle(fontWeight: FontWeight.w900)),
          ),
        ],
      ),
    );
    qty.dispose();
    document.dispose();
    supplier.dispose();
    note.dispose();
    return result;
  }

  Future<void> receive() async {
    if (actionBusy || id.isEmpty) return;
    final values = await _askReceipt();
    if (values == null) return;
    final qty = double.tryParse((values['qty'] ?? '').replaceAll(',', '.'));
    if (qty == null || qty <= 0) return;
    final unit = wmmWarehouseUnit(item);
    final before = wmmWarehouseStock(item);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Potwierdź przyjęcie'),
        content: Text(
          'Dodać +${wmmWarehouseDisplayAmount(qty, unit)} do ${wmmWarehouseName(item)}?\n\nStan: ${wmmWarehouseDisplayAmount(before, unit)} → ${wmmWarehouseDisplayAmount(before + qty, unit)}',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Anuluj')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kGreen),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('PRZYJMIJ', style: TextStyle(fontWeight: FontWeight.w900)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() {
      actionBusy = true;
      error = '';
    });
    try {
      final updated = await widget.api.receiveWarehouse(
        id,
        qty,
        document: values['document'] ?? '',
        supplier: values['supplier'] ?? '',
        note: values['note'] ?? '',
      );
      if (!mounted) return;
      setState(() => item = Map<String, dynamic>.from(updated));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Przyjęto +${wmmWarehouseDisplayAmount(qty, unit)}. Nowy stan: ${wmmWarehouseDisplayAmount(wmmWarehouseStock(item), unit)}.',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => error = e.toString());
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString()), behavior: SnackBarBehavior.floating),
      );
    } finally {
      if (mounted) setState(() => actionBusy = false);
    }
  }

  Widget _info(String label, String value, {String? help}) {
    return WmmDispositionInfoRow(label: label, value: value.isEmpty ? '—' : value, help: help);
  }

  @override
  Widget build(BuildContext context) {
    final name = wmmWarehouseName(item);
    final unit = wmmWarehouseUnit(item);
    final location = wmmWarehouseLocation(item);
    final kind = (item['rodzaj'] ?? item['typ'] ?? '').toString().trim();
    final size = (item['rozmiar'] ?? '').toString().trim();
    final rawLength = (item['dlugosc_sztangi_mm'] ?? item['dlugosc'] ?? item['długość'] ?? '').toString().trim();
    final lengthMm = double.tryParse(rawLength.replaceAll(',', '.'));
    final length = wmmWarehouseIsMillimetres(unit) && lengthMm != null
        ? wmmWarehouseDisplayAmount(lengthMm, unit) : rawLength;
    final section = (item['sekcja'] ?? '').toString().trim();
    final receipts = wmmWarehouseReceipts(item);
    Map<String, dynamic>? countedBars;
    for (final entry in wmmWarehouseCorrections(item)) {
      if (entry['bars'] is List) {
        countedBars = entry;
        break;
      }
    }
    final countedLabel = wmmStocktakeBarsLabel(countedBars?['bars']);

    return Scaffold(
      appBar: AppBar(
        title: Text(id.isEmpty ? 'Pozycja Magazynu' : id),
        actions: [
          IconButton(onPressed: actionBusy ? null : refresh, tooltip: 'Odśwież', icon: const Icon(Icons.refresh_rounded)),
        ],
      ),
      body: Stack(
        children: [
          RefreshIndicator(
            onRefresh: refresh,
            color: kOrange,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
              children: [
                RoundedCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.inventory_2_rounded, color: kOrange, size: 36),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(name.isEmpty ? id : name, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 21)),
                                const SizedBox(height: 3),
                                Text(id, style: const TextStyle(color: kMuted)),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Text(
                        wmmWarehouseStockLabel(item),
                        style: const TextStyle(color: kGreen, fontWeight: FontWeight.w900, fontSize: 30),
                      ),
                      const Text('Aktualny stan', style: TextStyle(color: kMuted, fontWeight: FontWeight.w700)),
                      if (countedLabel.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Text('Ostatni spis sztang: $countedLabel'),
                        if (countedBars?['ts'] is String)
                          Text((countedBars!['ts'] as String).replaceFirst('T', ' '),
                              style: const TextStyle(color: kMuted)),
                      ],
                      if (location.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            const Icon(Icons.place_outlined, color: kMuted, size: 18),
                            const SizedBox(width: 6),
                            Expanded(child: Text(location, style: const TextStyle(fontWeight: FontWeight.w800))),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                const SizedBox(height: 12),
                SizedBox(
                  height: 60,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: kGreen),
                    onPressed: actionBusy ? null : receive,
                    icon: const Icon(Icons.add_box_rounded, size: 26),
                    label: const Text('PRZYJMIJ MATERIAŁ', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
                  ),
                ),
                if (widget.canCorrect && item['can_adjust_stock'] == true) ...[
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: actionBusy ? null : adjust,
                    icon: const Icon(Icons.edit_note_rounded),
                    label: const Text('Wpisz stan po przeliczeniu'),
                  ),
                ],
                const SizedBox(height: 12),
                RoundedCard(
                  child: Material(
                    type: MaterialType.transparency,
                    child: ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: const Text('Szczegóły surowca'),
                      children: [
                        _info('Kod / ID', id),
                        _info('Nazwa', name),
                        if (kind.isNotEmpty) _info('Rodzaj', kind),
                        if (size.isNotEmpty) _info('Rozmiar', size),
                        if (length.isNotEmpty) _info('Długość', length),
                        _info(
                          'Jednostka',
                          unit.isEmpty ? 'Brak w kartotece' : unit,
                          help: 'Jednostka jest pobierana z WM i pozostaje niezmienna podczas przyjęcia. Wpisujesz wyłącznie ilość w tej jednostce.',
                        ),
                        if (section.isNotEmpty) _info('Sekcja', section),
                        _info('Lokalizacja', location.isEmpty ? 'Brak lokalizacji' : location),
                        const SizedBox(height: 8),
                        const Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Przyjęcie tylko zwiększa stan istniejącej pozycji.',
                                style: TextStyle(color: kMuted, fontSize: 12),
                              ),
                            ),
                            WmmHelpIcon(
                              text: 'Każde przyjęcie zapisuje ilość, użytkownika i czas w historii Magazynu. Aby wpisać ilość po przeliczeniu, użyj osobnej korekty stanu.',
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                WarehouseReceiptHistory(receipts: receipts, unit: unit),
                if (item['corrections'] is List)
                  RoundedCard(
                    child: Material(
                      type: MaterialType.transparency,
                      child: ExpansionTile(
                        title: const Text('Historia korekt'),
                        children: [
                          if (wmmWarehouseCorrections(item).isEmpty)
                            const ListTile(title: Text('Brak korekt')),
                          for (final entry in wmmWarehouseCorrections(item))
                            ListTile(
                              title: Text(wmmWarehouseCorrectionRange(entry, unit)),
                              subtitle: Text([
                                entry['ts'],
                                entry['user'],
                                entry['comment'],
                                wmmStocktakeBarsLabel(entry['bars']),
                              ].whereType<String>().where((s) => s.isNotEmpty).join(' • ')),
                            ),
                        ],
                      ),
                    ),
                  ),
                if (error.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(error, style: const TextStyle(color: kRed, fontWeight: FontWeight.w700)),
                ],
              ],
            ),
          ),
          if (actionBusy)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                  color: Colors.black.withValues(alpha: 0.18),
                  alignment: Alignment.center,
                  child: const CircularProgressIndicator(color: kOrange),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class WarehouseReceiptHistory extends StatelessWidget {
  const WarehouseReceiptHistory({super.key, required this.receipts, required this.unit});

  final List<Map<String, dynamic>> receipts;
  final String unit;

  @override
  Widget build(BuildContext context) {
    return RoundedCard(
      child: Material(
        type: MaterialType.transparency,
        child: ExpansionTile(
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(top: 4),
          leading: const Icon(Icons.history_rounded, color: kOrange),
          title: const Text('Historia przyjęć', style: TextStyle(fontWeight: FontWeight.w900)),
          subtitle: Text('${receipts.length} wpisów', style: const TextStyle(color: kMuted)),
          children: receipts.isEmpty
              ? const [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: EdgeInsets.only(bottom: 8),
                      child: Text('Brak zapisanych przyjęć.', style: TextStyle(color: kMuted)),
                    ),
                  ),
                ]
              : receipts.map((row) {
                  final qtyRaw = row['qty'] ?? row['ilosc'] ?? 0;
                  final qty = qtyRaw is num
                      ? qtyRaw.toDouble()
                      : double.tryParse(qtyRaw.toString().replaceAll(',', '.')) ?? 0;
                  final when = (row['ts'] ?? row['timestamp'] ?? row['data'] ?? '').toString().trim();
                  final who = (row['user'] ?? row['kto'] ?? '').toString().trim();
                  final document = (row['document'] ?? row['dokument'] ?? '').toString().trim();
                  final supplier = (row['supplier'] ?? row['dostawca'] ?? '').toString().trim();
                  final note = (row['comment'] ?? row['uwaga'] ?? '').toString().trim();
                  final rowUnit = (row['jednostka'] ?? unit).toString().trim();
                  final details = [document, supplier, note].where((value) => value.isNotEmpty).join(' • ');
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Padding(
                          padding: EdgeInsets.only(top: 4),
                          child: Icon(Icons.add_circle_rounded, color: kGreen, size: 18),
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '+${wmmWarehouseDisplayAmount(qty, rowUnit)}',
                                style: const TextStyle(color: kGreen, fontWeight: FontWeight.w900),
                              ),
                              Text(
                                [who, when].where((value) => value.isNotEmpty).join(' • '),
                                style: const TextStyle(color: kMuted, fontSize: 12),
                              ),
                              if (details.isNotEmpty) ...[
                                const SizedBox(height: 3),
                                Text(details, style: const TextStyle(color: Color(0xFFD3D7DC), fontSize: 12)),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  );
                }).toList(),
        ),
      ),
    );
  }
}
'''


def replace_required(source: str, old: str, new: str, label: str) -> str:
    if old not in source:
        raise RuntimeError(f"Nie znaleziono punktu montażu: {label}")
    return source.replace(old, new, 1)


def main() -> None:
    path = Path("lib/main.dart")
    source = path.read_text(encoding="utf-8")

    source = replace_required(
        source,
        "              GridView.count(",
        "              if (wmmCanReviewStock(context)) WmmStockChecksShortcut(api: api),\n"
        "              GridView.count(",
        "skrót kontroli stanu nad kafelkami",
    )
    source = replace_required(source, OLD_HOME_TILE, NEW_HOME_TILE, "kafelek Magazyn")
    source = replace_required(source, WAREHOUSE_API_OLD, WAREHOUSE_API_NEW, "API przyjęcia Magazynu")
    if "class WarehouseScreen extends StatefulWidget" not in source:
        source = source.rstrip() + "\n\n" + WAREHOUSE_UI.strip() + "\n"

    source = re.sub(
        r"const String kWmmCurrentVersion = '[^']+';",
        f"const String kWmmCurrentVersion = '{APP_VERSION}';",
        source,
        count=1,
    )
    source = re.sub(
        r"Warsztat Menager Mobile \d+\.\d+\.\d+ BETA",
        f"Warsztat Menager Mobile {APP_VERSION} BETA",
        source,
    )
    path.write_text(source, encoding="utf-8")

    manifest = Path("android/app/src/main/AndroidManifest.xml")
    if manifest.is_file():
        text = manifest.read_text(encoding="utf-8")
        text = re.sub(
            r'android:label="WMM(?: \d+\.\d+\.\d+)? BETA"',
            f'android:label="WMM {APP_VERSION} BETA"',
            text,
            count=1,
        )
        manifest.write_text(text, encoding="utf-8")


if __name__ == "__main__":
    main()
