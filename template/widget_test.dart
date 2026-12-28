import 'dart:convert';

import 'package:cidex_mobile/main.dart';
import 'package:crypto/crypto.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _partsFixture = <String, dynamic>{
  'id': '0052',
  'produkt': 'Produkt testowy',
  'ilosc': 800,
  'partie': [400, 400],
  'wmm_polprodukty': [
    {
      'kod': 'P1', 'nazwa': 'Płaskownik', 'potrzeba': 800, 'do_wykonania': 800,
      'pozostalo': 800,
      'operacje': [
        {'nazwa': 'Cięcie', 'do_wykonania': 800, 'dostepna': true},
      ],
    },
  ],
  'wmm_partie': [
    for (final index in [1, 2])
      {
        'numer': index, 'ilosc': 400,
        'polprodukty': {
          'P1': {'potrzeba': 400, 'z_magazynu': 0, 'do_wykonania': 400},
        },
      },
  ],
};

class _PartsTestApi extends WmApi {
  _PartsTestApi() : super(const ApiConfig(baseUrl: 'http://localhost:8765', token: 'test'));

  @override
  Future<Map<String, dynamic>> orderDetail(String id) async => _partsFixture;
}

class _SemiPhotoTestApi extends WmApi {
  _SemiPhotoTestApi()
      : super(const ApiConfig(baseUrl: 'http://localhost:8765', token: 'test'));

  // JPEG 16 × 12 używany wyłącznie przez atrapę API.
  String? image =
      '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRof'
      'Hh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIR'
      'whMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/'
      'wAARCAAMABADASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAT/xAAUEAEAAAAAAAAA'
      'AAAAAAAAAAAA/8QAFAEBAAAAAAAAAAAAAAAAAAAABf/EABQRAQAAAAAAAAAAAAAAAAAAAAD/'
      '2gAMAwEAAhEDEQA/AJQD4F//2Q==';

  @override
  Future<Map<String, dynamic>> orderDetail(String id) async => {
    ..._partsFixture,
    'wmm_polprodukty': [
      for (final semi in wmmPlanistaSemiproducts(_partsFixture))
        {...semi, if (image != null) 'wmm_polprodukt_jpeg': image},
    ],
  };
}

class _BatchWriteTestApi extends WmApi {
  _BatchWriteTestApi() : super(const ApiConfig(baseUrl: 'http://localhost:8765', token: 'test'));

  final writes = <int?>[];

  @override
  Future<Map<String, dynamic>> orderDetail(String id) async => {
    ..._partsFixture,
    'wmm_odhaczanie_partii': true,
    'wmm_revision': 'rev-test',
    'wmm_partie': [
      for (final index in [1, 2])
        {
          'numer': index, 'ilosc': 400,
          'polprodukty': {
            'P1': {
              'potrzeba': 400, 'z_magazynu': 0, 'do_wykonania': 400,
              'operacje': [
                {
                  'nazwa': 'Cięcie', 'do_wykonania': 400,
                  'wykonano': writes.contains(index) ? 400 : 0,
                  'wykonana': writes.contains(index),
                  'dostepna': !writes.contains(index),
                },
              ],
            },
          },
        },
    ],
  };

  @override
  Future<Map<String, dynamic>> completePlanistaOperation({
    required String orderId,
    required String semiproductCode,
    required String operation,
    required String baseRevision,
    int? partNumber,
  }) async {
    expect(orderId, '0052');
    expect(semiproductCode, 'P1');
    expect(operation, 'Cięcie');
    expect(baseRevision, 'rev-test');
    writes.add(partNumber);
    return orderDetail(orderId);
  }
}

class _CorrectionApi extends WmApi {
  _CorrectionApi() : super(const ApiConfig(baseUrl: 'http://localhost:8765', token: 'test'));

  final writes = <List<Object>>[];
  static final initial = <String, dynamic>{
    'id': 'SUR-1',
    'nazwa': 'Profil',
    'stan': 100,
    'jednostka': 'm',
    'can_adjust_stock': true,
    'corrections': [],
  };

  @override
  Future<Map<String, dynamic>> postJson(String path, Map<String, dynamic> body) async {
    final bars = body['bars'];
    expect(path, bars == null
        ? '/api/v1/warehouse/SUR-1/adjust'
        : '/api/v1/warehouse/SUR-1/adjust-bars');
    expect(body['request_id'], isA<String>().having((id) => id.isNotEmpty, 'not empty', true));
    final stock = body['stock'] as double;
    final expectedStock = body['expected_stock'] as double;
    final reason = body['reason'] as String;
    writes.add(['SUR-1', stock, expectedStock, reason]);
    return {
      'item': {
        ...initial,
        'stan': stock,
        'corrections': [
          {'stan_przed': expectedStock, 'stan_po': stock, 'user': 'Edwin',
            'comment': reason, if (bars != null) 'bars': bars},
        ],
      },
    };
  }
}

class _StockChecksApi extends WmApi {
  _StockChecksApi({this.stale = false}) : super(const ApiConfig(baseUrl: 'http://localhost:8765', token: 'test'));

  final bool stale;
  int loads = 0;
  bool done = false;
  final writes = <List<String>>[];

  @override
  Future<Map<String, dynamic>> warehouseChecks() async {
    loads++;
    return {
      'ok': true, 'days': 14,
      'items': [
        if (!done) {
          'id': 'SR1', 'nazwa': 'Profil', 'jednostka': 'mm',
          'stan': 6000, 'dlugosc_sztangi_mm': 3000,
          'priority': true, 'revision': loads == 1 ? 'r1' : 'r2',
        },
      ],
    };
  }

  @override
  Future<void> confirmWarehouseCheck(String id, String revision) async {
    writes.add([id, revision]);
    if (stale) throw ApiException('Zmiana stanu', statusCode: 409);
    done = true;
  }
}

void main() {
  testWidgets('kontrola pokazuje sztangi i wymaga świadomego potwierdzenia', (tester) async {
    final api = _StockChecksApi();
    await tester.pumpWidget(MaterialApp(home: WmmStockChecksScreen(api: api)));
    await tester.pumpAndSettle();
    expect(find.text('Na stanie: ≈2 sztangi (6 m)'), findsOneWidget);
    expect(find.text('Pilne'), findsOneWidget);
    await tester.tap(find.text('Stan zgodny'));
    await tester.pumpAndSettle();
    expect(api.writes, isEmpty);
    await tester.tap(find.text('Tak, stan zgodny'));
    await tester.pumpAndSettle();
    expect(api.writes.single, ['SR1', 'r1']);
    expect(find.text('Zapisano kontrolę stanu.'), findsOneWidget);
    expect(find.text('Stan zgodny'), findsNothing);
  });

  testWidgets('konflikt odświeża kontrolę i nie sugeruje zapisu', (tester) async {
    final api = _StockChecksApi(stale: true);
    await tester.pumpWidget(MaterialApp(home: WmmStockChecksScreen(api: api)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Stan zgodny'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tak, stan zgodny'));
    await tester.pumpAndSettle();
    expect(api.loads, 2);
    expect(find.textContaining('Dane zmieniły się'), findsOneWidget);
    expect(find.text('Zapisano kontrolę stanu.'), findsNothing);
  });

  test('lista najpierw pokazuje sztangi, a metry w nawiasie', () {
    final item = <String, dynamic>{'stan': 165000, 'jednostka': 'mm', 'dlugosc': 6000};
    expect(wmmWarehouseStockLabel(item), '≈27,5 sztangi (165 m)');
    expect(wmmWarehouseStockLabel({...item, 'stan': 0}), '0 sztang (0 m)');
    expect(wmmWarehouseStockLabel({...item, 'stan': 2}), '<1 sztangi (0,002 m)');
    expect(wmmWarehouseStockLabel({...item, 'dlugosc': 0}), '165 m');
    expect(wmmWarehouseStockLabel({'stan': 25, 'jednostka': 'szt.'}), '25 szt.');
    final counted = {...item, 'stan': 120000, 'corrections': [
      {'stan_po': 120000, 'ts': '2026-12-20T12:05:00Z',
       'bars': [{'count': 40, 'length_mm': 3000}]},
    ]};
    expect(wmmWarehouseStockLabel(counted), '40 sztang (120 m)');
    expect(wmmWarehouseStockLabel({...counted, 'stan': 126000}), '≈21 sztang (126 m)');
    expect(wmmWarehouseStockLabel({...counted, 'receipts': [
      {'ts': '2026-12-20T12:06:00Z'},
    ]}), '≈20 sztang (120 m)');
  });

  test('Magazyn pokazuje metry, a API zachowuje mm i jednostki sztuk', () {
    expect(wmmWarehouseDisplayAmount(165000, 'mm'), '165 m');
    expect(wmmWarehouseDisplayAmount(70918, 'mm'), '70,918 m');
    expect(wmmWarehouseDisplayAmount(6, 'szt.'), '6 szt.');
    expect(wmmWarehouseParseDisplayAmount('70,918', 'mm'), closeTo(70918, 0.000001));
    expect(wmmWarehouseParseDisplayAmount('6', 'szt.'), 6);
    expect(wmmWarehouseParseDisplayAmount('NaN', 'mm'), isNull);
  });

  test('korekta sztang: 40 po 3 m, inna długość i walidacja', () {
    final row = wmmStocktakeBarRow('40', '3');
    final other = wmmStocktakeBarRow('2', '1,25');
    expect(row, {'count': 40, 'length_mm': 3000});
    expect(other, {'count': 2, 'length_mm': 1250});
    expect(wmmStocktakeBarsLabel([row, other]), '40 × 3 m  +  2 × 1,25 m');
    expect(wmmStocktakeBarRow('0', '3'), {'count': 0, 'length_mm': 3000});
    for (final input in ['NaN', 'Infinity', '-1', '0', '3.0005']) {
      expect(wmmStocktakeBarRow('40', input), isNull);
    }
    expect(wmmStocktakeBarRow('1,5', '3'), isNull);
  });

  test('stan faktyczny pozwala na zero i przecinek, odrzuca błędne wartości', () {
    expect(wmmWarehouseActualQuantity('0'), 0);
    expect(wmmWarehouseActualQuantity('86,5'), 86.5);
    for (final value in ['', 'NaN', 'Infinity', '-1', 'abc']) {
      expect(wmmWarehouseActualQuantity(value), isNull);
    }
  });

  testWidgets('korekta podaje stan końcowy, pokazuje różnicę i historię', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = _CorrectionApi();
    await tester.pumpWidget(MaterialApp(
      home: WarehouseItemScreen(api: api, initial: _CorrectionApi.initial, canCorrect: true),
    ));
    final button = find.text('Wpisz stan po przeliczeniu');
    await tester.scrollUntilVisible(button, 150);
    await tester.tap(button);
    await tester.pumpAndSettle();
    final stock = find.byKey(const ValueKey('warehouse-actual-stock'));
    await tester.enterText(stock, '86');
    await tester.pump();
    expect(find.text('100 m → 86 m (korekta -14 m)'), findsOneWidget);
    expect(api.writes, isEmpty);
    await tester.enterText(find.widgetWithText(TextField, 'Powód korekty'), 'Przeliczenie');
    await tester.pump();
    final save = find.widgetWithText(FilledButton, 'Zapisz korektę');
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    final checked = find.byKey(const ValueKey('warehouse-settlement-checked'));
    await tester.ensureVisible(checked);
    await tester.tap(checked);
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(api.writes.single, ['SUR-1', 86.0, 100.0, 'Przeliczenie']);
    final history = find.text('Historia korekt');
    await tester.scrollUntilVisible(history, 100);
    await tester.tap(history);
    await tester.pumpAndSettle();
    expect(find.text('Edwin • Przeliczenie'), findsOneWidget);
  });

  testWidgets('brygadzista zapisuje 40 sztang po 3 m', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = _CorrectionApi();
    await tester.pumpWidget(MaterialApp(
      home: WarehouseItemScreen(api: api, canCorrect: true, initial: {
        ..._CorrectionApi.initial, 'stan': 100000, 'jednostka': 'mm',
        'can_adjust_bars': true,
      }),
    ));
    final button = find.text('Wpisz stan po przeliczeniu');
    await tester.scrollUntilVisible(button, 150);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('warehouse-actual-stock')), findsNothing);
    await tester.enterText(find.byKey(const ValueKey('warehouse-bar-count-0')), '40');
    await tester.enterText(find.byKey(const ValueKey('warehouse-bar-length-0')), '3');
    await tester.pump();
    expect(find.text('40 × 3 m = 120 m'), findsOneWidget);
    final reason = find.widgetWithText(TextField, 'Powód korekty');
    await tester.ensureVisible(reason);
    await tester.enterText(reason, 'Spis');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Zapisz korektę'));
    await tester.pumpAndSettle();
    expect(api.writes.single, ['SUR-1', 120000.0, 100000.0, 'Spis']);
    final snapshot = find.text('Ostatni spis sztang: 40 × 3 m');
    tester.state<ScrollableState>(find.byType(Scrollable).first).position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(snapshot, findsOneWidget);
  });

  test('WMM ma klienta WM i formularz dodawania zlecenia', () {
    const config = ApiConfig(baseUrl: 'http://10.0.2.2:8765', token: 'ABC123');
    final api = WmApi(config);
    final screen = AddOrderScreen(api: api);

    expect(api.baseUrl, 'http://10.0.2.2:8765');
    expect(screen.api, same(api));
    expect(fmtNumber(5.0), '5');
    expect(api.headers['X-WMM-Key'], 'ABC123');
    expect(api.headers['X-Cidex-Token'], 'ABC123');
  });

  test('WMM odczytuje kod QR połączenia z WM', () {
    final pairing = WmmPairingData.parse(
      'WMM://CONNECT?host=192.168.1.50&port=8765&key=AB12CD',
    );

    expect(pairing.baseUrl, 'http://192.168.1.50:8765');
    expect(pairing.key, 'AB12CD');
  });

  test('WMM 0.5.16 pokazuje statusy maszyn jak WM', () {
    expect(wmmMachineStatusLabel('ok'), 'Sprawna');
    expect(wmmMachineStatusLabel('alert'), 'Serwis / przegląd');
    expect(wmmMachineStatusLabel('warn'), 'Awaria');
    expect(wmmMachineStatusLabel('warm'), 'Awaria');
  });

  test('WMM opisuje historię narzędzia po polsku i ze szczegółami', () {
    final status = <String, dynamic>{
      'ts': '2026-09-17T07:49:00',
      'by': 'Edwin',
      'action': 'status_changed',
      'z': 'Przegląd',
      'na': 'W ostrzeniu',
    };
    final task = <String, dynamic>{
      'ts': '2026-09-17T07:48:30',
      'by': 'Edwin',
      'action': 'task_done',
      'title': 'Demontaż elementów trących',
    };

    expect(wmmHistoryActionLabel(status), 'Zmiana statusu');
    expect(wmmHistoryDetails(status), 'Przegląd → W ostrzeniu');
    expect(wmmHistoryActionLabel(task), 'Zadanie wykonane');
    expect(wmmHistoryDetails(task), 'Demontaż elementów trących');
  });

  test('WMM grupuje historię z tej samej minuty i tego samego autora', () {
    final groups = wmmHistoryGroups(<Map<String, dynamic>>[
      {'ts': '2026-09-17T07:48:10', 'by': 'Edwin', 'action': 'task_added', 'title': 'Kontrola'},
      {'ts': '2026-09-17T07:48:50', 'by': 'Edwin', 'action': 'task_done', 'title': 'Kontrola'},
      {'ts': '2026-09-17T07:49:00', 'by': 'Edwin', 'action': 'status_changed', 'z': 'Przegląd', 'na': 'W ostrzeniu'},
      {'ts': '2026-09-17T07:50:00', 'by': '', 'action': 'info'},
    ]);

    expect(groups.length, 2);
    expect((groups.last['items'] as List).length, 2);
  });

  test('WMM 0.5.16 ma centrum powiadomień z klientem WM', () {
    const config = ApiConfig(baseUrl: 'http://10.0.2.2:8765', token: 'ABC123');
    final api = WmApi(config);
    final screen = WmmNotificationsScreen(api: api);
    expect(screen.api, same(api));
  });

  test('WMM 0.5.16 porównuje wersje aktualizacji', () {
    expect(kWmmCurrentVersion, '0.5.16');
    expect(wmmCompareVersions('0.5.16', '0.5.15'), greaterThan(0));
    expect(wmmCompareVersions('0.5.16', '0.5.16'), 0);
    expect(wmmCompareVersions('0.5.15', '0.5.16'), lessThan(0));
  });

  test('WMM 0.5.16 rozpoznaje QR maszyny i narzędzia', () {
    expect(
      wmmParseObjectQr('CIDEX:MACHINE:42'),
      {'entity': 'machine', 'id': '42'},
    );
    expect(
      wmmParseObjectQr('WMM:MASZYNA:71'),
      {'entity': 'machine', 'id': '71'},
    );
    expect(
      wmmParseObjectQr('WMM:TOOL:001'),
      {'entity': 'tool', 'id': '001'},
    );
    expect(
      wmmParseObjectQr('WMM:NARZEDZIE:500'),
      {'entity': 'tool', 'id': '500'},
    );
    expect(
      wmmParseObjectQr('WM:PLANISTA:ORDER:000012'),
      {'entity': 'order', 'id': '000012'},
    );
    expect(wmmQrEntity({'entity': 'tool'}), 'tool');
    expect(wmmQrObjectId({'nr_ewid': '42'}), '42');
  });

  test('WMM 0.5.16 ma baner aktualizacji dostępny przed logowaniem', () {
    final banner = WmmHomeVersionBanner(onOpenUpdates: () {});
    expect(banner.onOpenUpdates, isNotNull);
  });

  test('WMM 0.5.16 ma pełny obieg Dyspozycji zgodny z WM', () {
    expect(wmmDispositionStatusLabel('nowa'), 'Nowa');
    expect(wmmDispositionStatusLabel('w_toku'), 'W toku');
    expect(wmmDispositionStatusLabel('wstrzymana'), 'Wstrzymana');
    expect(wmmDispositionStatusLabel('zamknieta'), 'Zakończona');

    expect(wmmDispositionAllowedTargets('nowa'), ['w_toku']);
    expect(wmmDispositionAllowedTargets('w_toku'), ['wstrzymana', 'zamknieta']);
    expect(wmmDispositionAllowedTargets('wstrzymana'), ['w_toku', 'zamknieta']);
    expect(wmmDispositionAllowedTargets('zamknieta'), isEmpty);

    expect(wmmDispositionPriorityLabel('krytyczny'), 'Krytyczny');
    expect(wmmDispositionTypeLabel('maszyna'), 'Maszyna');
    expect(wmmDispositionTypeLabel('narzedzie'), 'Narzędzie');
    expect(
      wmmDispositionAssignment({'dla_wszystkich': true, 'przypisane_do': 'Edwin'}),
      'Wszyscy',
    );
    expect(
      wmmDispositionAssignment({'dla_wszystkich': false, 'przypisane_do': 'Edwin'}),
      'Edwin',
    );

    const config = ApiConfig(baseUrl: 'http://10.0.2.2:8765', token: 'ABC123');
    final api = WmApi(config);
    final list = DispositionsScreen(api: api);
    final detail = DispositionScreen(
      api: api,
      initial: const {'id': 'DYSP-TEST', 'status': 'nowa'},
    );
    expect(list.api, same(api));
    expect(detail.api, same(api));
    expect(detail.initial['id'], 'DYSP-TEST');
  });

  test('WMM 0.5.16 ma Magazyn z przyjęciem bez edycji kartoteki', () {
    const row = <String, dynamic>{
      'kod': 'SR001',
      'nazwa': 'Pręt fi8',
      'jednostka': 'kg',
      'stan': 12.5,
      'lokalizacja': 'Regał A1',
      'receipts': [
        {'qty': 2.5, 'user': 'edwin', 'ts': '2026-09-14T09:00:00'},
      ],
    };

    expect(wmmWarehouseItemId(row), 'SR001');
    expect(wmmWarehouseName(row), 'Pręt fi8');
    expect(wmmWarehouseUnit(row), 'kg');
    expect(wmmWarehouseStock(row), 12.5);
    expect(wmmWarehouseLocation(row), 'Regał A1');
    expect(wmmWarehouseReceipts(row), hasLength(1));
    expect(wmmWarehouseNumber(12.5), '12.5');

    const config = ApiConfig(baseUrl: 'http://10.0.2.2:8765', token: 'ABC123');
    final api = WmApi(config);
    final list = WarehouseScreen(api: api);
    final detail = WarehouseItemScreen(api: api, initial: row);
    expect(list.api, same(api));
    expect(detail.api, same(api));
    expect(wmmWarehouseItemId(detail.initial), 'SR001');
  });
  test('WMM zachowuje request-id także przy nowej instancji klienta', () async {
    SharedPreferences.setMockInitialValues({});
    const config = ApiConfig(baseUrl: 'http://10.0.2.2:8765', token: 'ABC123');
    final api = WmApi(config);
    const path = '/api/v1/tools/001/status';
    const payload = '{"status":"READY","note":"test-restart-0529"}';

    final first = await api.beginWriteRequest(path, payload);
    final afterRestart = await WmApi(config).beginWriteRequest(path, payload);
    expect(afterRestart, first);
    expect(api.writeHeaders(first)['X-WMM-Request-ID'], first);

    await api.completeWriteRequest(path, payload);
    final next = await WmApi(config).beginWriteRequest(path, payload);
    expect(next, isNot(first));
    await api.completeWriteRequest(path, payload);
  });

  test('WMM rozpoznaje aktualny status po kodzie albo etykiecie', () {
    const option = <String, dynamic>{'id': 'READY', 'name': 'Dostępne'};
    expect(wmmToolStatusIsCurrent(const {'status': 'READY'}, option), isTrue);
    expect(wmmToolStatusIsCurrent(const {'status': 'Dostępne'}, option), isTrue);
    expect(wmmToolStatusIsCurrent(const {'status_label': 'Dostępne'}, option), isTrue);
    expect(wmmToolStatusIsCurrent(const {'status': 'Do naprawy'}, option), isFalse);
  });

  test('WMM 0.5.30 dodaje rewizję do uwagi maszyny', () {
    expect(
      wmmMachineNotePayload('Wyciek oleju', 'rev-123'),
      {'note': 'Wyciek oleju', 'base_revision': 'rev-123'},
    );
  });

  test('WMM 0.5.30 photo fingerprint depends on bytes, not picker path', () async {
    SharedPreferences.setMockInitialValues({});
    final digest = sha256.convert(utf8.encode('identyczne zdjęcie')).toString();
    final payloadKey = wmmPhotoPayloadKey(digest, 1234);

    expect(payloadKey, 'photo:$digest:1234');
    expect(payloadKey, isNot(contains('/storage/emulated/0/')));
    const config = ApiConfig(baseUrl: 'http://10.0.2.2:8765', token: 'ABC123');
    final first = await WmApi(config).beginWriteRequest(
      '/api/v1/tools/001/photos', payloadKey,
    );
    final retry = await WmApi(config).beginWriteRequest(
      '/api/v1/tools/001/photos', wmmPhotoPayloadKey(digest, 1234),
    );
    expect(retry, first);
    await WmApi(config).completeWriteRequest(
      '/api/v1/tools/001/photos', payloadKey,
    );
  });


  test('WMM 0.5.31: zamknięte dyspozycje zawsze na końcu', () {
    final items = <Map<String, dynamic>>[
      {'id': 'C', 'status': 'zamknieta', 'priorytet': 'krytyczny'},
      {'id': 'X', 'status': 'nieznany', 'priorytet': 'niski'},
      {'id': 'P', 'status': 'w_toku', 'priorytet': 'wysoki'},
      {'id': 'N', 'status': 'nowa', 'priorytet': 'normalny'},
    ];
    final visible = wmmVisibleDispositions(items, '', 'all');
    expect(visible.map((item) => item['id']).toList(), ['N', 'P', 'X', 'C']);
    expect(items.first['id'], 'C'); // bez modyfikowania danych źródłowych
  });

  test('WMM 0.5.31: filtr działa razem z wyszukiwaniem', () {
    final items = <Map<String, dynamic>>[
      {'id': 'N', 'status': 'nowa', 'tytul': 'Przegląd'},
      {'id': 'P', 'status': 'w_toku', 'tytul': 'Naprawa'},
      {'id': 'C', 'status': 'zamknieta', 'tytul': 'Przegląd'},
    ];
    expect(wmmVisibleDispositions(items, '', 'active').length, 2);
    expect(wmmVisibleDispositions(items, '', 'zamknieta').single['id'], 'C');
    expect(wmmVisibleDispositions(items, 'Przegląd', 'nowa').single['id'], 'N');
    expect(wmmVisibleDispositions(items, '', 'all').length, 3);
    expect(wmmDispositionFilterValue('nieznany'), 'all');
  });

  test('WMM 0.5.31: filtr jest zachowany po ponownym otwarciu', () async {
    SharedPreferences.setMockInitialValues({});
    final first = await SharedPreferences.getInstance();
    await first.setString(wmmDispositionFilterKey, 'zamknieta');
    final reopened = await SharedPreferences.getInstance();
    expect(
      wmmDispositionFilterValue(reopened.getString(wmmDispositionFilterKey)),
      'zamknieta',
    );
  });


  test('WMM 0.5.33 formatuje długość w mm i metrach', () {
    expect(wmmMmWithMeters(245), '245 mm (0.245 m)');
    expect(wmmMmWithMeters(6000), '6000 mm (6 m)');
  });

  test('WMM Planista pokazuje półprodukty i stan operacji', () {
    final order = <String, dynamic>{
      'id': '000015',
      'wmm_polprodukty': [
        {
          'kod': 'POL-019',
          'nazwa': 'Ośka blatu',
          'do_wykonania': 50,
          'operacje': [
            {
              'nazwa': 'Cięcie',
              'wykonano': 50,
              'do_wykonania': 50,
              'wykonana': true,
              'dostepna': false,
            },
            {
              'nazwa': 'Wiercenie',
              'wykonano': 0,
              'do_wykonania': 50,
              'wykonana': false,
              'dostepna': true,
            },
          ],
        },
      ],
    };

    final semis = wmmPlanistaSemiproducts(order);
    expect(semis, hasLength(1));
    expect(semis.single['nazwa'], 'Ośka blatu');
    final operations = wmmPlanistaOperations(semis.single);
    expect(operations, hasLength(2));
    expect(wmmPlanistaOperationCompleted(operations.first), isTrue);
    expect(wmmPlanistaOperationCompleted(operations.last), isFalse);

    const config = ApiConfig(baseUrl: 'http://10.0.2.2:8765', token: 'ABC123');
    final api = WmApi(config);
    final detail = PlanistaOrderScreen(api: api, initial: order);
    expect(detail.api, same(api));
    expect(detail.initial['id'], '000015');
  });

  test('WMM 0.5.37 podpowiada uruchomienie WM w trybie API przy braku połączenia', () {
    final text = wmmConnectionErrorText(Exception('timeout'));
    expect(text, contains('Uruchom WM na komputerze'));
    expect(text, contains('API/WMM'));
    expect(text, contains('tej samej sieci Wi-Fi'));
  });

  test('WMM 0.5.37 wylogowanie przekazuje identyfikator bieżącej sesji', () {
    expect(
      wmmLogoutPayload(' session-123 '),
      {'session_id': 'session-123'},
    );
  });

  test('WMM pokazuje partie bez przenoszenia postępu między nimi', () {
    final parts = wmmPlanistaParts(_partsFixture);
    expect(parts.map((part) => part['ilosc']), [400, 400]);
    final row = wmmPlanistaPartSemis(_partsFixture, parts.last).single;
    expect(row['do_wykonania'], 400);
    expect(wmmPlanistaParts({..._partsFixture, 'ilosc': 801}), isEmpty);
    final oldServer = {..._partsFixture}..remove('wmm_partie');
    expect(wmmPlanistaParts(oldServer), hasLength(2));
    expect(wmmPlanistaPartSemis(oldServer, wmmPlanistaParts(oldServer).first), isEmpty);
  });

  testWidgets('WMM w podglądzie partii nie pozwala odhaczyć całości', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: PlanistaOrderScreen(api: _PartsTestApi(), initial: _partsFixture),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('wmm_part_picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Partia 2/2 · 400 szt.').last);
    await tester.pumpAndSettle();
    expect(find.text('Partia 2/2: 400 szt.'), findsOneWidget);
    expect(find.byType(CheckboxListTile), findsNothing);
    expect(find.text('Ilość: 800'), findsNothing);
  });

  test('Po zapisaniu operacji zdjęcie pozostaje przy właściwym półprodukcie', () {
    const photoKey = 'wmm_polprodukt_jpeg';
    final old = {
      'wmm_polprodukty': [
        {'kod': 'P1', photoKey: 'zdjecie-p1', 'wykonano': 0},
        {'kod': 'P2', photoKey: 'zdjecie-p2', 'wykonano': 0},
        {'kod': 'P4', photoKey: 'zdjecie-p4', 'wykonano': 0},
      ],
    };
    final updated = {
      'wmm_polprodukty': [
        {'kod': 'P2', 'wykonano': 1},
        {'kod': 'P3', 'wykonano': 0},
        {'kod': 'P1', photoKey: null, 'wykonano': 2},
      ],
    };
    final merged = wmmPlanistaSemiproducts(
      wmmPlanistaMergeOperationResult(old, updated),
    );
    expect(merged, [
      {'kod': 'P2', photoKey: 'zdjecie-p2', 'wykonano': 1},
      {'kod': 'P3', 'wykonano': 0},
      {'kod': 'P1', photoKey: null, 'wykonano': 2},
    ]);
  });

  testWidgets('Zdjęcie półproduktu działa na całym zleceniu i w partii', (tester) async {
    final api = _SemiPhotoTestApi();
    await tester.pumpWidget(MaterialApp(
      home: PlanistaOrderScreen(api: api, initial: _partsFixture),
    ));
    await tester.pumpAndSettle();
    final picture = find.byType(Image);
    expect(picture, findsOneWidget);
    await tester.ensureVisible(picture);
    await tester.tap(picture);
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
    Navigator.of(tester.element(find.byType(Dialog))).pop();
    await tester.pumpAndSettle();

    final picker = find.byKey(const ValueKey('wmm_part_picker'));
    await tester.ensureVisible(picker);
    await tester.tap(picker);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Partia 2/2 · 400 szt.').last);
    await tester.pumpAndSettle();
    expect(find.text('Partia 2/2: 400 szt.'), findsOneWidget);
    expect(picture, findsOneWidget);

    api.image = '%%invalid%%';
    await tester.tap(find.byTooltip('Odśwież'));
    await tester.pumpAndSettle();
    expect(find.text('Płaskownik'), findsOneWidget);
    expect(picture, findsNothing);

    api.image = null;
    await tester.tap(find.byTooltip('Odśwież'));
    await tester.pumpAndSettle();
    expect(find.text('Płaskownik'), findsOneWidget);
    expect(picture, findsNothing);
  });

  testWidgets('WMM odhacza operację tylko w wybranej partii', (tester) async {
    final api = _BatchWriteTestApi();
    await tester.pumpWidget(MaterialApp(
      home: PlanistaOrderScreen(api: api, initial: _partsFixture),
    ));
    await tester.pumpAndSettle();
    final checkbox = find.byType(CheckboxListTile);
    final picker = find.byKey(const ValueKey('wmm_part_picker'));
    expect(tester.widget<CheckboxListTile>(checkbox).onChanged, isNull);

    Future<void> choose(int number) async {
      await tester.ensureVisible(picker);
      await tester.tap(picker);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Partia $number/2 · 400 szt.').last);
      await tester.pumpAndSettle();
    }

    await choose(2);
    expect(tester.widget<CheckboxListTile>(checkbox).onChanged, isNotNull);
    await tester.ensureVisible(checkbox);
    await tester.tap(checkbox);
    await tester.pumpAndSettle();
    expect(find.textContaining('Partia 2 · Oznaczyć'), findsOneWidget);
    await tester.tap(find.text('ODHACZ'));
    await tester.pumpAndSettle();
    expect(api.writes, [2]);
    expect(tester.widget<CheckboxListTile>(checkbox).value, true);
    await choose(1);
    expect(tester.widget<CheckboxListTile>(checkbox).value, false);
  });

  testWidgets('QR karty otwiera wskazaną partię zamiast całego zlecenia', (tester) async {
    final qr = wmmParseObjectQr('WM:PLANISTA:ORDER:0052:PART:2')!;
    expect(qr['id'], '0052');
    expect(wmmParseObjectQr('WM:PLANISTA:ORDER:0052:PART:0'), isNull);
    await tester.pumpWidget(MaterialApp(
      home: PlanistaOrderScreen(
        api: _BatchWriteTestApi(),
        initial: {'id': qr['id']},
        initialPart: int.parse(qr['part']!),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Partia 2/2: 400 szt.'), findsOneWidget);
    expect(find.text('Ilość: 800'), findsNothing);
    expect(tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).onChanged, isNotNull);
  });

  test('WMM 0.5.38 rozróżnia stan sesji po powrocie z tła', () {
    expect(
      wmmSessionStateLabel(WmmSessionCheckState.connected),
      'Połączono z Warsztat Menager',
    );
    expect(
      wmmSessionStateLabel(WmmSessionCheckState.offline),
      'Brak połączenia z Warsztat Menager',
    );
    expect(
      wmmSessionStateLabel(WmmSessionCheckState.expired),
      'Sesja wygasła',
    );
  });

  test('WMM 0.5.38 ekran logowania przyjmuje komunikat o wygasłej sesji', () {
    const config = ApiConfig(baseUrl: 'http://10.0.2.2:8765', token: 'ABC123');
    const gate = WmmLoginGate(
      initialConfig: config,
      initialNotice: 'Sesja WMM wygasła. Zaloguj się ponownie.',
    );
    expect(gate.initialNotice, contains('Sesja WMM wygasła'));
  });

}
