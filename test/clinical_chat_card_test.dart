import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:malva_mental_health/src/models.dart';
import 'package:malva_mental_health/src/screens/chat/clinical_chat_card.dart';
import 'package:malva_mental_health/src/time/wib.dart';

void main() {
  setUpAll(() async {
    await (FontLoader('Roboto')
          ..addFont(rootBundle.load('assets/fonts/roboto-regular.ttf'))
          ..addFont(rootBundle.load('assets/fonts/roboto-bold.ttf')))
        .load();
    await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
        .load();
  });
  for (final kind in ['clinical_profile', 'session_summary']) {
    testWidgets('patient $kind notification render', (tester) async {
      tester.view.physicalSize = const Size(390, 380);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final boundary = GlobalKey();
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              backgroundColor: const Color(0xfff7f7fa),
              body: RepaintBoundary(
                  key: boundary,
                  child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: ClinicalChatCard(
                          message: ChatMessage(
                              id: 'profile',
                              senderId: 'pro',
                              senderName: 'Profesional',
                              text: '',
                              timestamp: wibFromParts(2026, 11, 29, 10, 5),
                              isMine: false,
                              kind: kind,
                              metadata: kind == 'session_summary'
                                  ? const {
                                      'published_note': true,
                                      'session_id': 'example'
                                    }
                                  : null),
                          isPatient: true,
                          onAction: () {}))))));
      await tester.pump();
      await tester.runAsync(() async {
        final png = await (boundary.currentContext!.findRenderObject()
                as RenderRepaintBoundary)
            .toImage(pixelRatio: 2);
        final bytes = await png.toByteData(format: ui.ImageByteFormat.png);
        final path =
            '${Directory.systemTemp.path}/malva-patient-${kind.replaceAll('_', '-')}-card.png';
        File(path).writeAsBytesSync(bytes!.buffer.asUint8List());
        png.dispose();
      });
      expect(tester.takeException(), isNull);
    });
  }
  for (final kind in ['clinical_profile', 'session_summary']) {
    testWidgets(
        'notification keeps the left accent without an outer border for $kind',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: ClinicalChatCard(
        message: ChatMessage(
            id: kind,
            senderId: 'pro',
            senderName: 'Profesional',
            text: '',
            timestamp: wibNow(),
            isMine: false,
            kind: kind,
            metadata: kind == 'session_summary'
                ? const {'session_id': 'session-1', 'published_note': true}
                : null),
        isPatient: true,
        onAction: () {},
      ))));
      final outer = find.byWidgetPredicate((widget) {
        if (widget is! Container || widget.decoration is! BoxDecoration) {
          return false;
        }
        final decoration = widget.decoration! as BoxDecoration;
        return decoration.gradient != null &&
            decoration.borderRadius == BorderRadius.circular(20);
      });
      expect(outer, findsOneWidget);
      final decoration =
          tester.widget<Container>(outer).decoration! as BoxDecoration;
      expect(decoration.border, isNull);
      expect(decoration.gradient, isNotNull);
      expect(
          find.text(kind == 'clinical_profile'
              ? 'Profil Klinis Pasien'
              : 'Catatan Sesi Konseling'),
          findsOneWidget);
      expect(find.byType(Divider), findsOneWidget);
    });

    testWidgets('$kind notification opens without embedding clinical contents',
        (tester) async {
      var opened = false;
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: ClinicalChatCard(
        message: ChatMessage(
            id: kind,
            senderId: 'pro',
            senderName: 'Profesional',
            text: '',
            timestamp: wibNow(),
            isMine: false,
            kind: kind,
            metadata: {'session_id': 'session-1', 'published_note': true}),
        isPatient: true,
        onAction: () => opened = true,
      ))));
      final profile = kind == 'clinical_profile';
      expect(
          find.text(
              profile ? 'Profil Klinis Pasien' : 'Catatan Sesi Konseling'),
          findsOneWidget);
      expect(find.text(profile ? 'Diperbarui' : 'Ringkasan'), findsOneWidget);
      await tester.tap(find
          .text(profile ? 'Lihat Profil Klinis' : 'Lihat Isi Catatan Sesi'));
      expect(opened, isTrue);
      expect(tester.takeException(), isNull);
    });
    testWidgets('$kind notification fits narrow large text', (tester) async {
      tester.view.physicalSize = const Size(300, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final at = wibFromParts(2026, 11, 29, 10, 2);
      await tester.pumpWidget(MaterialApp(
          home: MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
        child: Scaffold(
            body: SingleChildScrollView(
                child: ClinicalChatCard(
          message: ChatMessage(
              id: kind,
              senderId: 'pro',
              senderName: 'Profesional',
              text: '',
              timestamp: at,
              isMine: false,
              kind: kind,
              metadata: {'session_id': 'session-1', 'published_note': true}),
          isPatient: false,
          onAction: () {},
        ))),
      )));
      if (kind == 'session_summary') {
        final label = find.text('Lihat Isi Catatan Sesi');
        expect(tester.widget<Text>(label).maxLines, 1);
        expect(tester.widget<Text>(label).softWrap, isFalse);
        expect(find.ancestor(of: label, matching: find.byType(FittedBox)),
            findsNothing);
        final paragraph = tester.renderObject<RenderParagraph>(label);
        expect(paragraph.size.width,
            closeTo(paragraph.getMaxIntrinsicWidth(double.infinity), 1));
        final clock = find.text(formatWibBubbleTime(at));
        expect(tester.getTopLeft(clock).dy,
            greaterThan(tester.getBottomLeft(label).dy));
      }
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('legacy malformed metadata does not break chat rendering',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ClinicalChatCard(
      message: ChatMessage(
          id: 'old',
          senderId: 'p1',
          senderName: 'Pasien',
          text: 'Goals',
          timestamp: wibNow(),
          isMine: false,
          kind: 'goals',
          metadata: {'goals': 'bad', 'goal_ids': 1, 'size': 'unknown'}),
      isPatient: false,
    ))));
    expect(tester.takeException(), isNull);
  });
  testWidgets(
      'summary shows complete saved content inline without detail action',
      (tester) async {
    var opened = false;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ClinicalChatCard(
      message: ChatMessage(
          id: 'm1',
          senderId: 'pro1',
          senderName: 'Dokter',
          text: 'Rangkuman sesi',
          timestamp: wibFromParts(2026, 11, 6, 13, 8),
          isMine: false,
          kind: 'session_summary',
          metadata: {
            'goal_ids': ['g1'],
            'goals': [
              {'id': 'g1', 'title': 'Latihan napas', 'target_per_week': 4}
            ],
            'insight': 'Praktikkan perlahan.',
          }),
      isPatient: true,
      onAction: () => opened = true,
    ))));
    expect(find.text('Latihan napas'), findsOneWidget);
    expect(find.text('Praktikkan perlahan.'), findsOneWidget);
    expect(find.text('Rincian Hasil'), findsOneWidget);
    expect(find.text('Rangkuman Sesi'), findsOneWidget);
    expect(find.text('Catatan & Target Konseling'), findsOneWidget);
    expect(find.text('Target: 4x / minggu'), findsOneWidget);
    expect(find.text('06/11/2026'), findsOneWidget);
    expect(find.text('13:08'), findsOneWidget);
    expect(find.text('Lihat detail'), findsNothing);
    expect(find.byType(TextButton), findsNothing);
    await tester.tap(find.text('Latihan napas'));
    expect(opened, isFalse);
  });
  testWidgets('assessment action is available only to receiving patient',
      (tester) async {
    final message = ChatMessage(
        id: 'm1',
        senderId: 'pro1',
        senderName: 'Dokter',
        text: 'Permintaan asesmen',
        timestamp: wibNow(),
        isMine: false,
        kind: 'assessment_request',
        metadata: {'module_id': 'who5'});
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ClinicalChatCard(
                message: message, isPatient: false, onAction: () {}))));
    expect(find.text('Isi asesmen'), findsNothing);
    expect(find.text('Lihat Riwayat'), findsOneWidget);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ClinicalChatCard(
                message: message, isPatient: true, onAction: () {}))));
    expect(find.text('WHO-5 (Indeks Kesejahteraan)'), findsOneWidget);
    expect(find.text('5 Soal'), findsOneWidget);
    expect(find.text('Isi asesmen'), findsOneWidget);
  });
}
