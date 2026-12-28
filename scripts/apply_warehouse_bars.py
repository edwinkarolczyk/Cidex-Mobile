from __future__ import annotations

from pathlib import Path
import re


APP_VERSION = "0.5.17"

HELPERS = r'''
bool wmmWarehouseUsesBars(Map<String, dynamic> item) =>
    wmmWarehouseIsMillimetres(wmmWarehouseUnit(item));

// Like stocktaking, accept at most 1 km per bar. Never silently reinterpret m as mm.
double? wmmWarehouseReceiptLengthMetres(String text, {required bool millimetres}) {
  final raw = double.tryParse(text.trim().replaceAll(',', '.'));
  if (raw == null || !raw.isFinite || raw <= 0) return null;
  final metres = millimetres ? raw / 1000 : raw;
  return metres >= 0.001 && metres <= 1000 ? metres : null;
}

double? wmmWarehouseBarsTotal(String countText, String lengthText, {bool millimetres = false}) {
  final count = int.tryParse(countText.trim(), radix: 10);
  final length = wmmWarehouseReceiptLengthMetres(lengthText, millimetres: millimetres);
  if (count == null || count <= 0 || length == null) return null;
  final total = count * length;
  return total.isFinite ? total : null;
}

'''

ASK_RECEIPT = r'''  Future<Map<String, String>?> _askReceipt() async {
    final qty = TextEditingController();
    final barCount = TextEditingController();
    final rawLength = item['dlugosc_sztangi_mm'] ?? item['dlugosc'] ?? item['długość'];
    final catalogLength = wmmWarehouseReceiptLengthMetres(rawLength.toString(), millimetres: true);
    final barLength = TextEditingController(
      text: catalogLength == null ? '' : (catalogLength * 1000).round().toString(),
    );
    var lengthInMm = true;
    final document = TextEditingController();
    final supplier = TextEditingController();
    final note = TextEditingController();
    final unit = wmmWarehouseUnit(item);
    final barMode = wmmWarehouseUsesBars(item);
    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Row(
            children: [
              Expanded(child: Text('Przyjmij materiał')),
              WmmHelpIcon(
                text: 'Przyjęcie zwiększa wyłącznie stan istniejącego surowca. Podaj liczbę sztang i długość jednej. Sprawdź jednostkę obok pola i łączny metraż przed zapisem.',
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
                if (barMode) ...[
                  TextField(
                    controller: barCount,
                    onChanged: (_) => update(() {}),
                    autofocus: true,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Liczba sztang',
                      prefixIcon: Icon(Icons.view_stream_outlined),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: barLength,
                          onChanged: (_) => update(() {}),
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: InputDecoration(
                            labelText: 'Długość jednej sztangi',
                            hintText: lengthInMm ? 'np. 6000' : 'np. 6',
                            errorText: barLength.text.isNotEmpty &&
                                    wmmWarehouseReceiptLengthMetres(barLength.text, millimetres: lengthInMm) == null
                                ? (lengthInMm ? 'Sprawdź długość w mm' : 'Sprawdź metry: 6000 mm to 6 m')
                                : null,
                            errorMaxLines: 2,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      DropdownButton<bool>(
                        value: lengthInMm,
                        items: const [
                          DropdownMenuItem(value: true, child: Text('mm')),
                          DropdownMenuItem(value: false, child: Text('m')),
                        ],
                        onChanged: (selected) {
                          if (selected == null || selected == lengthInMm) return;
                          update(() {
                            final metres = wmmWarehouseReceiptLengthMetres(barLength.text, millimetres: lengthInMm);
                            lengthInMm = selected;
                            barLength.text = metres == null ? '' :
                                wmmWarehouseNumber(lengthInMm ? metres * 1000 : metres).replaceAll('.', ',');
                          });
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (wmmWarehouseBarsTotal(barCount.text, barLength.text, millimetres: lengthInMm)
                      case final double metres)
                    Text(
                      'Razem do przyjęcia: ${wmmWarehouseDisplayAmount(metres * 1000, 'mm')}',
                      style: const TextStyle(color: kGreen, fontWeight: FontWeight.w800),
                    ),
                ] else ...[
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
                ],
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
                  controller: document,
                  decoration: const InputDecoration(
                    labelText: 'Numer dokumentu (opcjonalnie)',
                    prefixIcon: Icon(Icons.description_outlined),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: note,
                  minLines: 2,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    labelText: 'Komentarz (opcjonalnie)',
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
                if (barMode) {
                  final count = int.tryParse(barCount.text.trim(), radix: 10);
                  final length = wmmWarehouseReceiptLengthMetres(barLength.text, millimetres: lengthInMm);
                  final totalMetres = wmmWarehouseBarsTotal(barCount.text, barLength.text, millimetres: lengthInMm);
                  final total = totalMetres == null ? null : totalMetres * 1000;
                  if (count == null || count <= 0) {
                    ScaffoldMessenger.of(dialogContext).showSnackBar(
                      const SnackBar(content: Text('Liczba sztang musi być dodatnią liczbą całkowitą.')),
                    );
                    return;
                  }
                  if (length == null || total == null || !total.isFinite) {
                    ScaffoldMessenger.of(dialogContext).showSnackBar(
                      const SnackBar(content: Text('Sprawdź długość i jednostkę: 6000 mm to 6 m.')),
                    );
                    return;
                  }
                  Navigator.pop(dialogContext, {
                    'qty': total.toString(),
                    'bar_count': count.toString(),
                    'bar_length': length.toString(),
                    'document': document.text.trim(),
                    'supplier': supplier.text.trim(),
                    'note': note.text.trim(),
                  });
                  return;
                }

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
      ),
    );
    qty.dispose();
    barCount.dispose();
    barLength.dispose();
    document.dispose();
    supplier.dispose();
    note.dispose();
    return result;
  }
'''

RECEIVE = r'''  Future<void> receive() async {
    if (actionBusy || id.isEmpty) return;
    final values = await _askReceipt();
    if (!mounted || values == null) return;
    final qty = double.tryParse((values['qty'] ?? '').replaceAll(',', '.'));
    if (qty == null || qty <= 0) return;
    final unit = wmmWarehouseUnit(item);
    final before = wmmWarehouseStock(item);
    final barCount = values['bar_count'] ?? '';
    final barLengthRaw = values['bar_length'] ?? '';
    final barLength = double.tryParse(barLengthRaw.replaceAll(',', '.'));
    final barSummary = barCount.isNotEmpty && barLength != null
        ? '$barCount szt. × ${wmmWarehouseNumber(barLength).replaceAll('.', ',')} m = ${wmmWarehouseDisplayAmount(qty, unit)}\n\n'
        : '';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Potwierdź przyjęcie'),
        content: Text(
          '${barSummary}Dodać +${wmmWarehouseDisplayAmount(qty, unit)} do ${wmmWarehouseName(item)}?\n\nStan: ${wmmWarehouseDisplayAmount(before, unit)} → ${wmmWarehouseDisplayAmount(before + qty, unit)}',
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
      final receiptText = barCount.isNotEmpty && barLength != null
          ? '$barCount szt. × ${wmmWarehouseNumber(barLength).replaceAll('.', ',')} m = +${wmmWarehouseDisplayAmount(qty, unit)}.'
          : 'Przyjęto +${wmmWarehouseDisplayAmount(qty, unit)}.';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '$receiptText Nowy stan: ${wmmWarehouseDisplayAmount(wmmWarehouseStock(item), unit)}.',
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
'''


def replace_function(source: str, start: str, end: str, replacement: str, label: str) -> str:
    begin = source.find(start)
    if begin < 0:
        raise RuntimeError(f"Nie znaleziono początku: {label}")
    finish = source.find(end, begin)
    if finish < 0:
        raise RuntimeError(f"Nie znaleziono końca: {label}")
    return source[:begin] + replacement + "\n" + source[finish:]


def main() -> None:
    path = Path("lib/main.dart")
    source = path.read_text(encoding="utf-8")

    marker = "String wmmWarehouseNumber(num value) {"
    if "bool wmmWarehouseUsesBars(" not in source:
        index = source.find(marker)
        if index < 0:
            raise RuntimeError("Nie znaleziono helperów Magazynu")
        source = source[:index] + HELPERS.strip() + "\n\n" + source[index:]

    source = replace_function(
        source,
        "  Future<Map<String, String>?> _askReceipt() async {",
        "  Future<void> receive() async {",
        ASK_RECEIPT.rstrip(),
        "formularz przyjęcia",
    )
    source = replace_function(
        source,
        "  Future<void> receive() async {",
        "  Widget _info(",
        RECEIVE.rstrip(),
        "zapis przyjęcia",
    )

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

    test = Path("test/widget_test.dart")
    if test.is_file():
        text = test.read_text(encoding="utf-8")
        text = text.replace("WMM 0.5.16", "WMM 0.5.17")
        text = text.replace("expect(kWmmCurrentVersion, '0.5.16');", "expect(kWmmCurrentVersion, '0.5.17');")
        text = text.replace("wmmCompareVersions('0.5.16', '0.5.15')", "wmmCompareVersions('0.5.17', '0.5.16')")
        text = text.replace("wmmCompareVersions('0.5.16', '0.5.16')", "wmmCompareVersions('0.5.17', '0.5.17')")
        text = text.replace("wmmCompareVersions('0.5.15', '0.5.16')", "wmmCompareVersions('0.5.16', '0.5.17')")
        closing = text.rfind("}\n")
        if closing < 0:
            raise RuntimeError("Nie znaleziono końca testów WMM")
        extra = r'''
  test('WMM 0.5.17 liczy dostawę sztang tak samo jak WM', () {
    expect(wmmWarehouseUsesBars({'jednostka': 'mm'}), isTrue);
    expect(wmmWarehouseUsesBars({'jednostka': 'szt'}), isFalse);
    expect(wmmWarehouseBarsTotal('1', '6000', millimetres: true), 6);
    expect(wmmWarehouseBarsTotal('1', '6'), 6);
    expect(wmmWarehouseBarsTotal('1', '6000'), isNull);
    expect(wmmWarehouseBarsTotal('10', '6000', millimetres: true), 60);
    expect(wmmWarehouseBarsTotal('2', '1,234'), 2.468);
    expect(wmmWarehouseBarsTotal('2.5', '6'), isNull);
    expect(wmmWarehouseBarsTotal('0', '6'), isNull);
    expect(wmmWarehouseBarsTotal('1', 'NaN'), isNull);
  });
'''
        text = text[:closing] + extra + text[closing:]
        test.write_text(text, encoding="utf-8")


if __name__ == "__main__":
    main()
