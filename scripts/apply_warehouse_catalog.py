"""Dodaj formularz wspólnej kartoteki do WMM Magazyn."""
from pathlib import Path


ACTION = r'''
  Future<void> addMaterial() async {
    if (busy || loadingCatalog || !widget.canCorrect) return;
    setState(() => loadingCatalog = true);
    try {
      final result = await widget.api.getJson('/api/v1/warehouse/catalog');
      if (!mounted) return;
      final data = result['kinds'];
      final kinds = data is List
          ? data.whereType<Map>().map(Map<String, dynamic>.from).toList()
          : <Map<String, dynamic>>[];
      if (kinds.isEmpty) throw ApiException('Brak rodzajów surowców w Planiście.');
      final code = await Navigator.of(context).push<String>(
        MaterialPageRoute(
          builder: (_) => WarehouseNewMaterialScreen(api: widget.api, kinds: kinds),
        ),
      );
      if (!mounted || code == null) return;
      search.clear();
      await load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Dodano $code do kartoteki Planisty. Stan dodasz przez „Przyjmij”.'),
        ));
      }
    } catch (e) {
      if (!mounted) return;
      final message = e is ApiException && e.statusCode == 404
          ? 'Dodawanie surowca wymaga nowszej wersji WM na komputerze.'
          : e.toString();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    } finally {
      if (mounted) setState(() => loadingCatalog = false);
    }
  }

'''

BUTTON = r'''
              if (widget.canCorrect)
                FilledButton.icon(
                  onPressed: busy || loadingCatalog ? null : addMaterial,
                  icon: const Icon(Icons.add_rounded),
                  label: Text(loadingCatalog ? 'Wczytuję rodzaje…' : 'Dodaj surowiec'),
                ),
'''

SCREEN = r'''
class WarehouseNewMaterialScreen extends StatefulWidget {
  const WarehouseNewMaterialScreen({super.key, required this.api, required this.kinds});

  final WmApi api;
  final List<Map<String, dynamic>> kinds;

  @override
  State<WarehouseNewMaterialScreen> createState() => _WarehouseNewMaterialScreenState();
}

class _WarehouseNewMaterialScreenState extends State<WarehouseNewMaterialScreen> {
  final form = GlobalKey<FormState>();
  final sizeText = TextEditingController();
  final lengthText = TextEditingController();
  int? selected;
  String? preset;
  String error = '';
  bool saving = false;

  Map<String, dynamic>? get kind => selected == null ? null : widget.kinds[selected!];
  bool get linear => kind?['unit'] == 'mm';

  @override
  void dispose() {
    sizeText.dispose();
    lengthText.dispose();
    super.dispose();
  }

  int? lengthInMm(String text) {
    final parts = RegExp(r'^([0-9]{1,4})(?:[.,]([0-9]{1,3}))?$')
        .firstMatch(text.trim());
    if (parts == null) return null;
    final mm = int.parse(parts.group(1)!) * 1000 +
        int.parse((parts.group(2) ?? '').padRight(3, '0'));
    return mm > 0 && mm <= 1000000 ? mm : null;
  }

  Future<void> save() async {
    if (saving || kind == null || !form.currentState!.validate()) return;
    final size = kind!['mode'] == 'brak' ? '' : (preset ?? sizeText.text.trim());
    final payload = <String, dynamic>{
      'kind': kind!['name'],
      'size': size,
      'length_mm': linear ? lengthInMm(lengthText.text)! : 0,
    };
    setState(() {
      saving = true;
      error = '';
    });
    try {
      final result = await widget.api.postJson('/api/v1/warehouse/catalog', payload);
      final item = result['item'];
      final code = item is Map ? wmmWarehouseItemId(Map<String, dynamic>.from(item)) : '';
      if (code.isEmpty) throw ApiException('WM nie potwierdził kodu surowca. Spróbuj ponownie.');
      if (mounted) Navigator.of(context).pop(code);
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = kind;
    final sizes = (current?['sizes'] as List? ?? const []).whereType<String>().toSet();
    final label = (current?['label'] ?? 'Wymiar').toString();
    return Scaffold(
      appBar: AppBar(title: const Text('Nowy surowiec')),
      body: SafeArea(
        child: Form(
          key: form,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              DropdownButtonFormField<int>(
                initialValue: selected,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Rodzaj z Planisty'),
                items: [
                  for (var i = 0; i < widget.kinds.length; i++)
                    DropdownMenuItem(
                      value: i,
                      child: Text(widget.kinds[i]['name'].toString(), overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: saving ? null : (value) => setState(() {
                  selected = value;
                  preset = null;
                  sizeText.clear();
                  error = '';
                }),
              ),
              if (current != null && current['mode'] != 'brak') ...[
                const SizedBox(height: 12),
                if (sizes.isEmpty)
                  TextFormField(
                    key: ValueKey('custom-size-$selected'),
                    controller: sizeText,
                    enabled: !saving,
                    maxLength: 120,
                    decoration: InputDecoration(labelText: label),
                    validator: (value) => (value ?? '').trim().isEmpty ? 'Podaj wymiar.' : null,
                  )
                else
                  DropdownButtonFormField<String>(
                    key: ValueKey('catalog-size-$selected'),
                    initialValue: preset,
                    isExpanded: true,
                    decoration: InputDecoration(labelText: label),
                    items: [
                      for (final size in sizes)
                        DropdownMenuItem(value: size, child: Text(size, overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: saving ? null : (value) => setState(() => preset = value),
                    validator: (value) => value == null ? 'Wybierz wymiar.' : null,
                  ),
              ],
              if (linear) ...[
                const SizedBox(height: 12),
                TextFormField(
                  controller: lengthText,
                  enabled: !saving,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Długość sztangi [m]', hintText: 'np. 3'),
                  validator: (value) =>
                      lengthInMm(value ?? '') == null ? 'Podaj długość, np. 3 lub 6,5.' : null,
                ),
              ],
              const SizedBox(height: 18),
              const Text('Karta pojawi się w Planiście. Stan początkowy: 0. Dostawę dodasz przez „Przyjmij”.'),
              if (error.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ],
              const SizedBox(height: 16),
              FilledButton(
                onPressed: current == null || saving ? null : save,
                child: Text(saving ? 'Zapisuję…' : 'Zapisz surowiec'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

'''

TEST_API = r'''
class _RawCatalogApi extends WmApi {
  _RawCatalogApi() : super(const ApiConfig(baseUrl: 'http://localhost', token: 'test'));

  Map<String, dynamic>? submitted;
  String? submittedPath;

  @override
  Future<Map<String, dynamic>> postJson(String path, Map<String, dynamic> body) async {
    submittedPath = path;
    submitted = body;
    return {'ok': true, 'item': {'id': 'SUR-003'}};
  }
}

'''

TEST_CASE = r'''
  testWidgets('Nowy surowiec wysyła wybrany rodzaj, wymiar i metry przeliczone na mm', (tester) async {
    final api = _RawCatalogApi();
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(context).push<String>(MaterialPageRoute(
            builder: (_) => WarehouseNewMaterialScreen(api: api, kinds: const [
              {'name': 'Profil', 'mode': 'wymiar', 'unit': 'mm',
               'label': 'Wymiar', 'sizes': ['20×20×2']},
              {'name': 'Śruba', 'mode': 'szt', 'unit': 'szt', 'label': 'Oznaczenie', 'sizes': []},
            ]),
          )),
          child: const Text('Otwórz'),
        ),
      ),
    ));
    await tester.tap(find.text('Otwórz'));
    await tester.pumpAndSettle();
    expect(find.text('Długość sztangi [m]'), findsNothing);
    await tester.tap(find.text('Rodzaj z Planisty'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Profil').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Wymiar'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('20×20×2').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '3,25');
    await tester.ensureVisible(find.text('Zapisz surowiec'));
    await tester.tap(find.text('Zapisz surowiec'));
    await tester.pumpAndSettle();
    expect(api.submittedPath, '/api/v1/warehouse/catalog');
    expect(api.submitted, {'kind': 'Profil', 'size': '20×20×2', 'length_mm': 3250});
    expect(find.text('Otwórz'), findsOneWidget);
  });
'''


def main():
    path = Path("lib/main.dart")
    source = path.read_text(encoding="utf-8")
    start = source.index("class _WarehouseScreenState ")
    end = source.index("class WarehouseItemScreen ", start)
    state = source[start:end]
    state = state.replace("  bool busy = true;", "  bool busy = true;\n  bool loadingCatalog = false;", 1)
    state = state.replace("  List<Map<String, dynamic>> get visible", ACTION + "  List<Map<String, dynamic>> get visible", 1)
    mark = "              children: [\n                TextField("
    assert state.count(mark) == 1
    state = state.replace(mark, "              children: [" + BUTTON + "                TextField(", 1)
    path.write_text(source[:start] + state + SCREEN + source[end:], encoding="utf-8")

    test = Path("test/widget_test.dart")
    content = test.read_text(encoding="utf-8")
    at = content.index("void main()")
    content = content[:at] + TEST_API + content[at:]
    end = content.rindex("}")
    test.write_text(content[:end] + TEST_CASE + content[end:], encoding="utf-8")


if __name__ == "__main__":
    main()
