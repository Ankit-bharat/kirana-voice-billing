import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart';
import 'package:print_bluetooth_thermal/print_bluetooth_thermal.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:url_launcher/url_launcher.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const KiranaBillingApp());
}

class KiranaBillingApp extends StatelessWidget {
  const KiranaBillingApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Kirana Voice Billing',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.green.shade700),
        useMaterial3: true,
        appBarTheme: AppBarTheme(
          backgroundColor: Colors.green.shade700,
          foregroundColor: Colors.white,
          elevation: 1,
        ),
      ),
      home: const HomeScreen(),
    );
  }
}

// ==================== FORMAT HELPERS ====================

String fmtMoney(double value) {
  if (value == value.roundToDouble()) {
    return value.toInt().toString();
  }
  return value.toStringAsFixed(2);
}

String fmtDateTime(DateTime dt) {
  final d = dt.day.toString().padLeft(2, '0');
  final m = dt.month.toString().padLeft(2, '0');
  final y = dt.year;
  final h = dt.hour.toString().padLeft(2, '0');
  final min = dt.minute.toString().padLeft(2, '0');
  return '$d/$m/$y $h:$min';
}

bool isSameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

String sanitizeForThermalPrinter(String input) {
  // Replace non-ASCII characters (such as rupee symbol) for standard ESC/POS printers
  return input
      .replaceAll('₹', 'Rs.')
      .replaceAll(RegExp(r'[^\x20-\x7E]'), '')
      .trim();
}

// ==================== DATA MODELS ====================

class AppSettings {
  String shopName;
  String shopAddress;
  String shopPhone;
  int paperWidth; // 58 or 80
  bool useGeminiAi;
  String geminiApiKey;
  String geminiModel;

  AppSettings({
    this.shopName = 'My Kirana Store',
    this.shopAddress = 'Main Market Road',
    this.shopPhone = '',
    this.paperWidth = 58,
    this.useGeminiAi = false,
    this.geminiApiKey = '',
    this.geminiModel = 'gemini-2.5-flash',
  });

  Map<String, dynamic> toJson() => {
        'shopName': shopName,
        'shopAddress': shopAddress,
        'shopPhone': shopPhone,
        'paperWidth': paperWidth,
        'useGeminiAi': useGeminiAi,
        'geminiApiKey': geminiApiKey,
        'geminiModel': geminiModel,
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) => AppSettings(
        shopName: json['shopName'] ?? 'My Kirana Store',
        shopAddress: json['shopAddress'] ?? 'Main Market Road',
        shopPhone: json['shopPhone'] ?? '',
        paperWidth: json['paperWidth'] == 80 ? 80 : 58,
        useGeminiAi: json['useGeminiAi'] ?? false,
        geminiApiKey: json['geminiApiKey'] ?? '',
        geminiModel: (json['geminiModel'] as String?)?.trim().isNotEmpty == true
            ? json['geminiModel']
            : 'gemini-2.5-flash',
      );
}

class KiranaItem {
  String id;
  String name;
  List<String> aliases;
  String unit; // kg, litre, packet, piece
  double rate;

  KiranaItem({
    required this.id,
    required this.name,
    required this.aliases,
    required this.unit,
    required this.rate,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'aliases': aliases,
        'unit': unit,
        'rate': rate,
      };

  factory KiranaItem.fromJson(Map<String, dynamic> json) => KiranaItem(
        id: json['id'] ?? DateTime.now().millisecondsSinceEpoch.toString(),
        name: json['name'] ?? '',
        aliases: List<String>.from(json['aliases'] ?? const []),
        unit: json['unit'] ?? 'kg',
        rate: (json['rate'] as num?)?.toDouble() ?? 0.0,
      );
}

class BillLine {
  String name;
  double qty;
  String unit;
  double rate;
  bool isAmountBased;
  double? fixedAmount;
  bool isUnknown;

  BillLine({
    required this.name,
    required this.qty,
    required this.unit,
    required this.rate,
    this.isAmountBased = false,
    this.fixedAmount,
    this.isUnknown = false,
  });

  double get total {
    if (isAmountBased && fixedAmount != null) {
      return double.parse(fixedAmount!.toStringAsFixed(2));
    }
    return double.parse((qty * rate).toStringAsFixed(2));
  }

  String get qtyDisplay {
    if (isAmountBased && fixedAmount != null) {
      return 'Rs.${fmtMoney(fixedAmount!)} worth';
    }
    if (unit == 'kg' && qty > 0 && qty < 1) {
      return '${(qty * 1000).round()} gm';
    }
    if (unit == 'litre' && qty > 0 && qty < 1) {
      return '${(qty * 1000).round()} ml';
    }
    final cleanQty = qty == qty.roundToDouble()
        ? qty.toInt().toString()
        : qty
            .toStringAsFixed(2)
            .replaceAll(RegExp(r'0+$'), '')
            .replaceAll(RegExp(r'\.$'), '');
    return '$cleanQty $unit';
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'qty': qty,
        'unit': unit,
        'rate': rate,
        'isAmountBased': isAmountBased,
        'fixedAmount': fixedAmount,
        'isUnknown': isUnknown,
      };

  factory BillLine.fromJson(Map<String, dynamic> json) => BillLine(
        name: json['name'] ?? '',
        qty: (json['qty'] as num?)?.toDouble() ?? 1.0,
        unit: json['unit'] ?? 'piece',
        rate: (json['rate'] as num?)?.toDouble() ?? 0.0,
        isAmountBased: json['isAmountBased'] ?? false,
        fixedAmount: json['fixedAmount'] != null
            ? (json['fixedAmount'] as num).toDouble()
            : null,
        isUnknown: json['isUnknown'] ?? false,
      );
}

class SavedBill {
  String id;
  DateTime createdAt;
  List<BillLine> items;
  double subtotal;
  double discount;
  double roundOff;
  double total;
  String paymentMode; // Cash, UPI, Credit
  String? customerId;
  String? customerName;

  SavedBill({
    required this.id,
    required this.createdAt,
    required this.items,
    required this.subtotal,
    this.discount = 0.0,
    this.roundOff = 0.0,
    required this.total,
    this.paymentMode = 'Cash',
    this.customerId,
    this.customerName,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'createdAt': createdAt.toIso8601String(),
        'items': items.map((e) => e.toJson()).toList(),
        'subtotal': subtotal,
        'discount': discount,
        'roundOff': roundOff,
        'total': total,
        'paymentMode': paymentMode,
        'customerId': customerId,
        'customerName': customerName,
      };

  factory SavedBill.fromJson(Map<String, dynamic> json) => SavedBill(
        id: json['id'] ?? 'BILL',
        createdAt: DateTime.tryParse(json['createdAt'] ?? '') ?? DateTime.now(),
        items: (json['items'] as List? ?? const [])
            .map((e) => BillLine.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        subtotal: (json['subtotal'] as num?)?.toDouble() ??
            (json['total'] as num?)?.toDouble() ??
            0.0,
        discount: (json['discount'] as num?)?.toDouble() ?? 0.0,
        roundOff: (json['roundOff'] as num?)?.toDouble() ?? 0.0,
        total: (json['total'] as num?)?.toDouble() ?? 0.0,
        paymentMode: json['paymentMode'] ?? 'Cash',
        customerId: json['customerId'],
        customerName: json['customerName'],
      );
}

class KhataEntry {
  String id;
  DateTime date;
  String type; // 'debit' = credit bill given, 'credit' = payment received
  double amount;
  String note;

  KhataEntry({
    required this.id,
    required this.date,
    required this.type,
    required this.amount,
    required this.note,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'date': date.toIso8601String(),
        'type': type,
        'amount': amount,
        'note': note,
      };

  factory KhataEntry.fromJson(Map<String, dynamic> json) => KhataEntry(
        id: json['id'] ?? DateTime.now().millisecondsSinceEpoch.toString(),
        date: DateTime.tryParse(json['date'] ?? '') ?? DateTime.now(),
        type: json['type'] ?? 'debit',
        amount: (json['amount'] as num?)?.toDouble() ?? 0.0,
        note: json['note'] ?? '',
      );
}

class CustomerKhata {
  String id;
  String name;
  String phone;
  List<KhataEntry> entries;

  CustomerKhata({
    required this.id,
    required this.name,
    required this.phone,
    required this.entries,
  });

  double get balance {
    double sum = 0.0;
    for (final e in entries) {
      if (e.type == 'debit') {
        sum += e.amount;
      } else {
        sum -= e.amount;
      }
    }
    return double.parse(sum.toStringAsFixed(2));
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'phone': phone,
        'entries': entries.map((e) => e.toJson()).toList(),
      };

  factory CustomerKhata.fromJson(Map<String, dynamic> json) => CustomerKhata(
        id: json['id'] ?? DateTime.now().millisecondsSinceEpoch.toString(),
        name: json['name'] ?? '',
        phone: json['phone'] ?? '',
        entries: (json['entries'] as List? ?? const [])
            .map((e) => KhataEntry.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );
}

// ==================== DEFAULT ENGLISH KIRANA CATALOG ====================

List<KiranaItem> defaultKiranaCatalog() => [
      KiranaItem(
          id: '1',
          name: 'Sugar',
          aliases: ['sugar', 'cheeni', 'chini', 'shakkar', 'चीनी', 'शक्कर'],
          unit: 'kg',
          rate: 44),
      KiranaItem(
          id: '2',
          name: 'Wheat Flour (Atta)',
          aliases: ['wheat flour', 'flour', 'atta', 'aata', 'आटा'],
          unit: 'kg',
          rate: 36),
      KiranaItem(
          id: '3',
          name: 'Rice',
          aliases: ['rice', 'basmati', 'chawal', 'चावल'],
          unit: 'kg',
          rate: 65),
      KiranaItem(
          id: '4',
          name: 'Toor Dal',
          aliases: [
            'toor dal',
            'tuar dal',
            'arhar dal',
            'arhar',
            'toor',
            'dal',
            'तुअर दाल',
            'अरहर दाल'
          ],
          unit: 'kg',
          rate: 160),
      KiranaItem(
          id: '5',
          name: 'Moong Dal',
          aliases: ['moong dal', 'moong', 'मूंग दाल', 'मूंग'],
          unit: 'kg',
          rate: 130),
      KiranaItem(
          id: '6',
          name: 'Mustard Oil',
          aliases: [
            'mustard oil',
            'sarson oil',
            'sarson tel',
            'sarso tel',
            'oil',
            'tel',
            'सरसों तेल',
            'तेल'
          ],
          unit: 'litre',
          rate: 155),
      KiranaItem(
          id: '7',
          name: 'Refined Oil',
          aliases: [
            'refined oil',
            'refined',
            'fortune oil',
            'रिफाइंड',
            'रिफाइंड तेल'
          ],
          unit: 'litre',
          rate: 135),
      KiranaItem(
          id: '8',
          name: 'Cumin Seeds (Jeera)',
          aliases: ['cumin', 'cumin seeds', 'jeera', 'jira', 'जीरा'],
          unit: 'kg',
          rate: 420),
      KiranaItem(
          id: '9',
          name: 'Turmeric Powder',
          aliases: ['turmeric', 'turmeric powder', 'haldi', 'हल्दी'],
          unit: 'kg',
          rate: 260),
      KiranaItem(
          id: '10',
          name: 'Red Chilli Powder',
          aliases: [
            'chilli',
            'chili',
            'red chilli',
            'mirch',
            'mirchi',
            'lal mirch',
            'लाल मिर्च',
            'मिर्च'
          ],
          unit: 'kg',
          rate: 320),
      KiranaItem(
          id: '11',
          name: 'Coriander Powder',
          aliases: [
            'coriander',
            'coriander powder',
            'dhaniya',
            'dhania',
            'धनिया'
          ],
          unit: 'kg',
          rate: 220),
      KiranaItem(
          id: '12',
          name: 'Salt (Tata)',
          aliases: ['salt', 'tata salt', 'namak', 'नमक', 'टाटा नमक'],
          unit: 'packet',
          rate: 28),
      KiranaItem(
          id: '13',
          name: 'Tea Leaves',
          aliases: [
            'tea',
            'tea leaves',
            'chai',
            'chai patti',
            'चाय पत्ती',
            'चाय'
          ],
          unit: 'kg',
          rate: 460),
      KiranaItem(
          id: '14',
          name: 'Maggi Noodles',
          aliases: ['maggi', 'maggie', 'noodles', 'मैगी'],
          unit: 'packet',
          rate: 14),
      KiranaItem(
          id: '15',
          name: 'Parle-G Biscuit',
          aliases: ['biscuit', 'parle g', 'parle-g', 'बिस्किट', 'पार्ले जी'],
          unit: 'packet',
          rate: 10),
      KiranaItem(
          id: '16',
          name: 'Milk',
          aliases: ['milk', 'amul milk', 'doodh', 'dudh', 'दूध'],
          unit: 'litre',
          rate: 66),
      KiranaItem(
          id: '17',
          name: 'Gram Flour (Besan)',
          aliases: ['gram flour', 'besan', 'बेसन'],
          unit: 'kg',
          rate: 95),
      KiranaItem(
          id: '18',
          name: 'Flattened Rice (Poha)',
          aliases: ['flattened rice', 'poha', 'पोहा'],
          unit: 'kg',
          rate: 55),
      KiranaItem(
          id: '19',
          name: 'Bath Soap',
          aliases: ['soap', 'bath soap', 'sabun', 'lux', 'lifebuoy', 'साबुन'],
          unit: 'piece',
          rate: 35),
      KiranaItem(
          id: '20',
          name: 'Detergent Powder',
          aliases: [
            'detergent',
            'washing powder',
            'surf',
            'surf excel',
            'सर्फ',
            'डिटर्जेंट'
          ],
          unit: 'kg',
          rate: 140),
    ];

// ==================== OFFLINE VOICE PARSER ====================

class KiranaVoiceParser {
  static String _normalizeText(String input) {
    String text = input.toLowerCase().trim();

    // Convert Hindi numerals to ASCII digits
    const hindiDigits = {
      '०': '0',
      '१': '1',
      '२': '2',
      '३': '3',
      '४': '4',
      '५': '5',
      '६': '6',
      '७': '7',
      '८': '8',
      '९': '9',
    };
    hindiDigits.forEach((k, v) => text = text.replaceAll(k, v));

    // Normalize fractions and number words (English + Hinglish + Hindi speech tokens)
    final replacements = <RegExp, String>{
      RegExp(r'(?:^|\s)(dhai|ढाई)\s*(kilo|kg|किलो)(?=\s|$)'): ' 2.5 kg ',
      RegExp(r'(?:^|\s)(dedh|डेढ़|डेढ)\s*(kilo|kg|किलो)(?=\s|$)'): ' 1.5 kg ',
      RegExp(r'(?:^|\s)(paun|pauna|पौन|पौना)\s*(kilo|kg|किलो)(?=\s|$)'):
          ' 0.75 kg ',
      RegExp(r'(?:^|\s)(half|aadha|adha|आधा|आधी)\s*(kilo|kg|किलो)(?=\s|$)'):
          ' 0.5 kg ',
      RegExp(
              r'(?:^|\s)(quarter\s*kilo|quarter\s*kg|ek\s*paav|ek\s*pav|paav|pav|एक\s*पाव|पाव)(?=\s|$)'):
          ' 0.25 kg ',
      RegExp(
              r'(?:^|\s)(half|aadha|adha|आधा|आधी)\s*(litre|liter|ltr|लीटर|लिटर)(?=\s|$)'):
          ' 0.5 litre ',
      RegExp(r'(?:^|\s)(dedh|डेढ़|डेढ)\s*(litre|liter|ltr|लीटर|लिटर)(?=\s|$)'):
          ' 1.5 litre ',
      RegExp(r'(?:^|\s)(half|aadha|आधा)\s*(dozen|darjan|दर्जन)(?=\s|$)'):
          ' 6 piece ',
      RegExp(r'(?:^|\s)(one|ek|एक)\s*(dozen|darjan|दर्जन)(?=\s|$)'):
          ' 12 piece ',
      RegExp(r'(?:^|\s)(half|aadha|adha|आधा)(?=\s|$)'): ' 0.5 ',
      RegExp(r'(?:^|\s)(one|ek|एक)(?=\s|$)'): ' 1 ',
      RegExp(r'(?:^|\s)(two|do|दो)(?=\s|$)'): ' 2 ',
      RegExp(r'(?:^|\s)(three|teen|तीन)(?=\s|$)'): ' 3 ',
      RegExp(r'(?:^|\s)(four|char|chaar|चार)(?=\s|$)'): ' 4 ',
      RegExp(r'(?:^|\s)(five|paanch|panch|पांच|पाँच)(?=\s|$)'): ' 5 ',
      RegExp(r'(?:^|\s)(six|chhe|che|छह|छः)(?=\s|$)'): ' 6 ',
      RegExp(r'(?:^|\s)(seven|saat|सात)(?=\s|$)'): ' 7 ',
      RegExp(r'(?:^|\s)(eight|aath|आठ)(?=\s|$)'): ' 8 ',
      RegExp(r'(?:^|\s)(nine|nau|नौ)(?=\s|$)'): ' 9 ',
      RegExp(r'(?:^|\s)(ten|das|दस)(?=\s|$)'): ' 10 ',
    };

    replacements.forEach((pattern, rep) {
      text = text.replaceAll(pattern, rep);
    });

    text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return text;
  }

  static List<BillLine> parse(String rawSpeech, List<KiranaItem> catalog) {
    final normalized = _normalizeText(rawSpeech);
    if (normalized.isEmpty) return [];

    // Split on explicit separators
    final roughParts = normalized
        .split(RegExp(r',|\n|।|\s+(?:and|aur|और)\s+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();

    // Also split continuous phrases starting with a currency/quantity marker
    final List<String> segments = [];
    final boundaryRegex = RegExp(
      r'(?=(?:^|\s)(?:₹\s*\d|rs\.?\s*\d|\d+(?:\.\d+)?\s*(?:kg|kilo|किलो|gm|gram|g|ग्राम|litre|liter|ltr|लीटर|ml|packet|pkt|पैकेट|piece|pcs|pc|पीस|rupaye|rupee|rupees|rs|रुपये|रुपए|₹)(?:\s|$)))',
    );

    for (final part in roughParts) {
      final subParts = part
          .split(boundaryRegex)
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty);
      segments.addAll(subParts);
    }

    final List<BillLine> results = [];

    for (final seg in segments) {
      // 1. Check amount-based order: "50 rupees turmeric", "₹50 oil", "50 ka haldi"
      final rupeeMatch = RegExp(
        r'(?:(?:₹|rs\.?)\s*(\d+(?:\.\d+)?)|(\d+(?:\.\d+)?)\s*(?:rupaye|rupee|rupees|rs\.?|रुपये|रुपए|₹|ka|ki|ke|का|की|के)(?:\s|$))',
      ).firstMatch(seg);

      if (rupeeMatch != null) {
        final amountStr = rupeeMatch.group(1) ?? rupeeMatch.group(2) ?? '0';
        final amount = double.tryParse(amountStr) ?? 0.0;
        final itemQuery = seg
            .replaceFirst(rupeeMatch.group(0)!, ' ')
            .replaceAll(
                RegExp(
                    r'(?:^|\s)(?:worth|of|for|ka|ki|ke|wala|wali|का|की|के)(?=\s|$)'),
                ' ')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();

        if (amount > 0 && itemQuery.isNotEmpty) {
          final matched = _findBestItem(itemQuery, catalog);
          results.add(BillLine(
            name: matched?.name ?? _capitalize(itemQuery),
            qty: 1.0,
            unit: matched?.unit ?? 'item',
            rate: amount,
            isAmountBased: true,
            fixedAmount: amount,
            isUnknown: matched == null,
          ));
        }
        continue;
      }

      // 2. Check quantity + unit order: "2 kg sugar", "250 gm cumin"
      final qtyMatch = RegExp(
        r'(\d+(?:\.\d+)?)\s*(kg|kilo|किलो|gm|gram|g|ग्राम|litre|liter|ltr|लीटर|ml|packet|pkt|पैकेट|piece|pcs|pc|पीस)?(?=\s|$)',
      ).firstMatch(seg);

      double qty = 1.0;
      String? spokenUnit;
      String itemQuery = seg;

      if (qtyMatch != null) {
        qty = double.tryParse(qtyMatch.group(1) ?? '1') ?? 1.0;
        spokenUnit = _standardizeUnit(qtyMatch.group(2));
        itemQuery = seg
            .replaceFirst(qtyMatch.group(0)!, ' ')
            .replaceAll(RegExp(r'(?:^|\s)(?:of|ka|ki|ke|का|की|के)(?=\s|$)'), ' ')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
      }

      if (itemQuery.isEmpty) continue;

      final matched = _findBestItem(itemQuery, catalog);

      if (matched != null) {
        double finalQty = qty;
        String finalUnit = matched.unit;

        if (spokenUnit == 'gm' && matched.unit == 'kg') {
          finalQty = qty / 1000.0;
        } else if (spokenUnit == 'ml' && matched.unit == 'litre') {
          finalQty = qty / 1000.0;
        } else if (spokenUnit != null &&
            spokenUnit != 'gm' &&
            spokenUnit != 'ml') {
          finalUnit = spokenUnit;
        }

        results.add(BillLine(
          name: matched.name,
          qty: finalQty,
          unit: finalUnit,
          rate: matched.rate,
          isUnknown: false,
        ));
      } else {
        results.add(BillLine(
          name: _capitalize(itemQuery),
          qty: qty,
          unit: spokenUnit ?? 'piece',
          rate: 0.0,
          isUnknown: true,
        ));
      }
    }

    return results;
  }

  static String? _standardizeUnit(String? u) {
    if (u == null || u.isEmpty) return null;
    if (['kg', 'kilo', 'किलो'].contains(u)) return 'kg';
    if (['gm', 'gram', 'g', 'ग्राम'].contains(u)) return 'gm';
    if (['litre', 'liter', 'ltr', 'लीटर'].contains(u)) return 'litre';
    if (u == 'ml') return 'ml';
    if (['packet', 'pkt', 'पैकेट'].contains(u)) return 'packet';
    if (['piece', 'pcs', 'pc', 'पीस'].contains(u)) return 'piece';
    return u;
  }

  static KiranaItem? _findBestItem(String query, List<KiranaItem> catalog) {
    final q = query.toLowerCase().trim();
    if (q.isEmpty) return null;

    KiranaItem? bestMatch;
    int bestScore = 0;

    for (final item in catalog) {
      final baseName = item.name.split('(').first.trim().toLowerCase();
      final candidates = <String>{
        item.name.toLowerCase(),
        baseName,
        ...item.aliases.map((a) => a.toLowerCase().trim()),
      }.where((s) => s.isNotEmpty);

      for (final c in candidates) {
        if (c == q) return item;
        if (q.contains(c) || c.contains(q)) {
          final score = c.length * 2;
          if (score > bestScore) {
            bestScore = score;
            bestMatch = item;
          }
        }
      }
    }

    if (bestMatch != null) return bestMatch;

    // Fallback: token overlap matching
    final qWords = q.split(' ').where((w) => w.length >= 2).toSet();
    for (final item in catalog) {
      final haystack = '${item.name} ${item.aliases.join(" ")}'
          .toLowerCase()
          .split(RegExp(r'[\s()]+'));
      final overlap = qWords.where((w) => haystack.contains(w)).length;
      if (overlap > bestScore) {
        bestScore = overlap;
        bestMatch = item;
      }
    }
    return bestMatch;
  }

  static String _capitalize(String s) {
    if (s.isEmpty) return s;
    return s
        .split(' ')
        .map((w) => w.isEmpty ? w : w[0].toUpperCase() + w.substring(1))
        .join(' ');
  }
}

// ==================== GEMINI AI VOICE PARSER ====================

class GeminiVoiceService {
  static Future<List<BillLine>> parseOrder({
    required String spokenText,
    required List<KiranaItem> catalog,
    required String apiKey,
    required String model,
  }) async {
    final compactCatalog = catalog
        .map((e) => {
              'name': e.name,
              'aliases': e.aliases.take(6).toList(),
              'unit': e.unit,
              'rate': e.rate,
            })
        .toList();

    final prompt = '''
You are a grocery store billing parser for an Indian kirana shop.
Convert the spoken order into a JSON array of bill items using the provided Master Rate List.

Rules:
1. Understand English, Hinglish, and Hindi fractions (half kg = 0.5 kg, quarter/paav = 0.25 kg, dedh = 1.5, dhai = 2.5, paun = 0.75, dozen = 12 piece).
2. Convert gm to kg and ml to litre if the catalog unit is kg or litre.
3. For rupee-based orders (like "50 rupees turmeric" or "50 ka haldi"), set "isAmountBased": true, "fixedAmount": 50, "qty": 1, "rate": 50.
4. Match items against the catalog using name or aliases. Keep the catalog's English "name", "unit", and "rate".
5. If an item is not in the catalog, set "isUnknown": true, "rate": 0, and translate/capitalize its name in English.
6. Return ONLY a valid JSON array with no extra text.

Schema per object:
{"name": string, "qty": number, "unit": string, "rate": number, "isAmountBased": boolean, "fixedAmount": number|null, "isUnknown": boolean}

Master Rate List:
${jsonEncode(compactCatalog)}

Spoken Order:
"$spokenText"
''';

    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/${model.trim()}:generateContent?key=${apiKey.trim()}',
    );

    final response = await http
        .post(
          uri,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'contents': [
              {
                'parts': [
                  {'text': prompt}
                ]
              }
            ],
            'generationConfig': {
              'temperature': 0.1,
              'responseMimeType': 'application/json',
            }
          }),
        )
        .timeout(const Duration(seconds: 15));

    if (response.statusCode != 200) {
      throw Exception('Gemini API error (${response.statusCode})');
    }

    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    final candidates = decoded['candidates'] as List?;
    if (candidates == null || candidates.isEmpty) {
      throw Exception('Empty AI response');
    }

    String rawText =
        candidates[0]['content']['parts'][0]['text']?.toString() ?? '[]';
    rawText = rawText
        .replaceAll(RegExp(r'^```json\s*'), '')
        .replaceAll(RegExp(r'^```\s*'), '')
        .replaceAll(RegExp(r'\s*```$'), '')
        .trim();

    final parsedList = jsonDecode(rawText) as List;
    return parsedList
        .map((e) => BillLine.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }
}

// ==================== CSV IMPORT / EXPORT HELPER ====================

class CsvCatalogHelper {
  static String exportToCsv(List<KiranaItem> catalog) {
    final sb = StringBuffer();
    sb.writeln('Name,Aliases,Unit,Rate');
    for (final item in catalog) {
      final name = _escapeCsv(item.name);
      final aliases = _escapeCsv(item.aliases.join('|'));
      final unit = _escapeCsv(item.unit);
      final rate = fmtMoney(item.rate);
      sb.writeln('$name,$aliases,$unit,$rate');
    }
    return sb.toString();
  }

  static String _escapeCsv(String field) {
    if (field.contains(',') || field.contains('"') || field.contains('\n')) {
      return '"${field.replaceAll('"', '""')}"';
    }
    return field;
  }

  static List<String> _parseCsvLine(String line) {
    final List<String> fields = [];
    final sb = StringBuffer();
    bool inQuotes = false;

    for (int i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') {
        if (inQuotes && i + 1 < line.length && line[i + 1] == '"') {
          sb.write('"');
          i++;
        } else {
          inQuotes = !inQuotes;
        }
      } else if (ch == ',' && !inQuotes) {
        fields.add(sb.toString().trim());
        sb.clear();
      } else {
        sb.write(ch);
      }
    }
    fields.add(sb.toString().trim());
    return fields;
  }

  static String _normalizeUnit(String raw) {
    final u = raw.toLowerCase().trim();
    if (['kg', 'kilo', 'kgs'].contains(u)) return 'kg';
    if (['l', 'ltr', 'liter', 'litre', 'litres'].contains(u)) return 'litre';
    if (['pkt', 'pack', 'packet', 'packets'].contains(u)) return 'packet';
    if (['pc', 'pcs', 'piece', 'pieces'].contains(u)) return 'piece';
    return 'kg';
  }

  static ({int added, int updated, int skipped}) mergeCsvIntoCatalog(
    String csvText,
    List<KiranaItem> catalog,
  ) {
    final lines = csvText
        .split(RegExp(r'\r?\n'))
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();

    int added = 0;
    int updated = 0;
    int skipped = 0;

    for (int i = 0; i < lines.length; i++) {
      final cols = _parseCsvLine(lines[i]);
      if (cols.length < 3) {
        skipped++;
        continue;
      }

      // Skip header row
      if (i == 0 && cols[0].toLowerCase() == 'name') continue;

      String name;
      String aliasStr = '';
      String unitRaw;
      String rateRaw;

      if (cols.length >= 4) {
        name = cols[0].trim();
        aliasStr = cols[1].trim();
        unitRaw = cols[2].trim();
        rateRaw = cols[3].trim();
      } else {
        // Allow compact 3-column CSV: Name,Unit,Rate
        name = cols[0].trim();
        unitRaw = cols[1].trim();
        rateRaw = cols[2].trim();
      }

      final rate = double.tryParse(rateRaw.replaceAll(RegExp(r'[^0-9.]'), ''));
      if (name.isEmpty || rate == null || rate <= 0) {
        skipped++;
        continue;
      }

      final unit = _normalizeUnit(unitRaw);
      final aliases = aliasStr
          .split(RegExp(r'[|;]'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();

      final existingIndex = catalog
          .indexWhere((item) => item.name.toLowerCase() == name.toLowerCase());

      if (existingIndex >= 0) {
        catalog[existingIndex].unit = unit;
        catalog[existingIndex].rate = rate;
        if (aliases.isNotEmpty) {
          final merged = <String>{
            ...catalog[existingIndex].aliases,
            ...aliases
          };
          catalog[existingIndex].aliases = merged.toList();
        }
        updated++;
      } else {
        catalog.add(KiranaItem(
          id: '${DateTime.now().microsecondsSinceEpoch}_$i',
          name: name,
          aliases: aliases.isEmpty ? [name.toLowerCase()] : aliases,
          unit: unit,
          rate: rate,
        ));
        added++;
      }
    }

    return (added: added, updated: updated, skipped: skipped);
  }
}

// ==================== BLUETOOTH THERMAL PRINTER SERVICE ====================

class ThermalPrinterService {
  static Future<bool> requestBluetoothPermissions() async {
    final statuses = await [
      Permission.bluetoothConnect,
      Permission.bluetoothScan,
    ].request();
    final connectGranted =
        statuses[Permission.bluetoothConnect]?.isGranted ?? true;
    final scanGranted = statuses[Permission.bluetoothScan]?.isGranted ?? true;
    return connectGranted && scanGranted;
  }

  static Future<List<BluetoothInfo>> getPairedDevices() async {
    await requestBluetoothPermissions();
    return PrintBluetoothThermal.pairedBluetooths;
  }

  static Future<bool> isConnected() async {
    return PrintBluetoothThermal.connectionStatus;
  }

  static Future<bool> connect(String macAddress) async {
    await requestBluetoothPermissions();
    return PrintBluetoothThermal.connect(macPrinterAddress: macAddress);
  }

  static Future<bool> disconnect() async {
    return PrintBluetoothThermal.disconnect;
  }

  static Future<bool> printBill(SavedBill bill, AppSettings settings) async {
    final connected = await isConnected();
    if (!connected) return false;

    final profile = await CapabilityProfile.load();
    final generator = Generator(
      settings.paperWidth == 80 ? PaperSize.mm80 : PaperSize.mm58,
      profile,
    );
    List<int> bytes = [];

    bytes += generator.text(
      sanitizeForThermalPrinter(settings.shopName),
      styles: const PosStyles(
        align: PosAlign.center,
        bold: true,
        height: PosTextSize.size2,
        width: PosTextSize.size1,
      ),
    );
    if (settings.shopAddress.trim().isNotEmpty) {
      bytes += generator.text(
        sanitizeForThermalPrinter(settings.shopAddress),
        styles: const PosStyles(align: PosAlign.center),
      );
    }
    if (settings.shopPhone.trim().isNotEmpty) {
      bytes += generator.text(
        'Ph: ${sanitizeForThermalPrinter(settings.shopPhone)}',
        styles: const PosStyles(align: PosAlign.center),
      );
    }

    bytes += generator.hr();
    bytes += generator.text('Bill: ${bill.id}${fmtDateTime(bill.createdAt)}');
    if (bill.customerName != null && bill.customerName!.trim().isNotEmpty) {
      bytes += generator.text(
        'Customer: ${sanitizeForThermalPrinter(bill.customerName!)}',
      );
    }
    bytes += generator.text('Mode: ${bill.paymentMode}');
    bytes += generator.hr();

    // Column widths must sum to 12
    bytes += generator.row([
      PosColumn(text: 'Item', width: 5, styles: const PosStyles(bold: true)),
      PosColumn(text: 'Qty', width: 3, styles: const PosStyles(bold: true)),
      PosColumn(
        text: 'Amt',
        width: 4,
        styles: const PosStyles(align: PosAlign.right, bold: true),
      ),
    ]);
    bytes += generator.hr();

    final maxNameLen = settings.paperWidth == 80 ? 22 : 13;
    for (final line in bill.items) {
      final cleanName = sanitizeForThermalPrinter(line.name);
      final shortName = cleanName.length > maxNameLen
          ? '${cleanName.substring(0, maxNameLen - 1)}.'
          : cleanName;
      final qtyStr = sanitizeForThermalPrinter(
        line.isAmountBased ? 'Amt' : line.qtyDisplay,
      );
      bytes += generator.row([
        PosColumn(text: shortName, width: 5),
        PosColumn(text: qtyStr, width: 3),
        PosColumn(
          text: 'Rs.${fmtMoney(line.total)}',
          width: 4,
          styles: const PosStyles(align: PosAlign.right),
        ),
      ]);
    }

    bytes += generator.hr();
    if (bill.discount > 0 || bill.roundOff != 0) {
      bytes += generator.row([
        PosColumn(text: 'Subtotal', width: 7),
        PosColumn(
          text: 'Rs.${fmtMoney(bill.subtotal)}',
          width: 5,
          styles: const PosStyles(align: PosAlign.right),
        ),
      ]);
    }
    if (bill.discount > 0) {
      bytes += generator.row([
        PosColumn(text: 'Discount', width: 7),
        PosColumn(
          text: '-Rs.${fmtMoney(bill.discount)}',
          width: 5,
          styles: const PosStyles(align: PosAlign.right),
        ),
      ]);
    }
    if (bill.roundOff != 0) {
      final sign = bill.roundOff > 0 ? '+' : '';
      bytes += generator.row([
        PosColumn(text: 'Round Off', width: 7),
        PosColumn(
          text: '$sign${bill.roundOff.toStringAsFixed(2)}',
          width: 5,
          styles: const PosStyles(align: PosAlign.right),
        ),
      ]);
    }

    bytes += generator.row([
      PosColumn(
        text: 'TOTAL',
        width: 6,
        styles: const PosStyles(bold: true, height: PosTextSize.size2),
      ),
      PosColumn(
        text: 'Rs.${fmtMoney(bill.total)}',
        width: 6,
        styles: const PosStyles(
          align: PosAlign.right,
          bold: true,
          height: PosTextSize.size2,
        ),
      ),
    ]);

    bytes += generator.hr();
    bytes += generator.text(
      'Thank you! Visit again.',
      styles: const PosStyles(align: PosAlign.center),
    );
    bytes += generator.feed(3);
    bytes += generator.cut();

    return PrintBluetoothThermal.writeBytes(bytes);
  }

  static Future<bool> printTestReceipt(AppSettings settings) async {
    final testBill = SavedBill(
      id: 'TEST-01',
      createdAt: DateTime.now(),
      items: [
        BillLine(name: 'Sugar', qty: 2, unit: 'kg', rate: 44),
        BillLine(name: 'Mustard Oil', qty: 0.5, unit: 'litre', rate: 155),
      ],
      subtotal: 165.5,
      roundOff: 0.5,
      total: 166,
      paymentMode: 'Cash',
    );
    return printBill(testBill, settings);
  }
}

// ==================== WHATSAPP HELPER ====================

class WhatsAppHelper {
  static String _cleanIndianPhone(String raw) {
    final digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.length == 10) return '91$digits';
    return digits;
  }

  static Future<bool> shareBill({
    required SavedBill bill,
    required AppSettings settings,
    String? phone,
  }) async {
    final sb = StringBuffer();
    sb.writeln('*${settings.shopName}*');
    if (settings.shopAddress.trim().isNotEmpty) {
      sb.writeln(settings.shopAddress);
    }
    sb.writeln('Bill No: ${bill.id} \vert{}${fmtDateTime(bill.createdAt)}');
    if (bill.customerName != null && bill.customerName!.isNotEmpty) {
      sb.writeln('Customer: ${bill.customerName}');
    }
    sb.writeln('----------------------------');
    for (int i = 0; i < bill.items.length; i++) {
      final line = bill.items[i];
      sb.writeln(
        '${i + 1}.${line.name} (${line.qtyDisplay}) = Rs.${fmtMoney(line.total)}',
      );
    }
    sb.writeln('----------------------------');
    if (bill.discount > 0) {
      sb.writeln('Subtotal: Rs.${fmtMoney(bill.subtotal)}');
      sb.writeln('Discount: -Rs.${fmtMoney(bill.discount)}');
    }
    if (bill.roundOff != 0) {
      final sign = bill.roundOff > 0 ? '+' : '';
      sb.writeln('Round Off: $sign${bill.roundOff.toStringAsFixed(2)}');
    }
    sb.writeln('*TOTAL: Rs.${fmtMoney(bill.total)}* (${bill.paymentMode})');
    sb.writeln('Thank you! Visit again.');

    return _launchWhatsApp(sb.toString(), phone: phone);
  }

  static Future<bool> sendKhataReminder({
    required CustomerKhata customer,
    required AppSettings settings,
  }) async {
    final msg = 'Hello ${customer.name},\n'
        'This is a gentle reminder from *${settings.shopName}*.\n'
        'Your current pending Khata balance is *Rs.${fmtMoney(customer.balance)}*.\n'
        'Kindly pay at your convenience. Thank you!';
    return _launchWhatsApp(msg, phone: customer.phone);
  }

  static Future<bool> _launchWhatsApp(String text, {String? phone}) async {
    final cleanPhone = phone != null ? _cleanIndianPhone(phone) : '';
    final url = cleanPhone.isNotEmpty
        ? Uri.parse(
            '[https://wa.me/$cleanPhone?text=$](https://wa.me/$cleanPhone?text=$){Uri.encodeComponent(text)}')
        : Uri.parse('[https://wa.me/?text=$](https://wa.me/?text=$){Uri.encodeComponent(text)}');

    if (await canLaunchUrl(url)) {
      return launchUrl(url, mode: LaunchMode.externalApplication);
    }
    return false;
  }
}

// ==================== MAIN APP SCREEN ====================

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  static const _kCatalogKey = 'kirana_catalog_v2';
  static const _kHistoryKey = 'kirana_history_v2';
  static const _kKhataKey = 'kirana_khata_v2';
  static const _kSettingsKey = 'kirana_settings_v2';

  int _tabIndex = 0;

  // Speech & Input
  final SpeechToText _speech = SpeechToText();
  bool _speechReady = false;
  bool _isListening = false;
  bool _isAiParsing = false;
  String _localeId = 'en_IN';
  String _liveTranscript = '';

  final TextEditingController _manualInputCtrl = TextEditingController();
  final TextEditingController _rateSearchCtrl = TextEditingController();
  final TextEditingController _historySearchCtrl = TextEditingController();

  // Persistent Data
  AppSettings _settings = AppSettings();
  List<KiranaItem> _catalog = [];
  List<BillLine> _currentBill = [];
  List<SavedBill> _history = [];
  List<CustomerKhata> _customers = [];

  // Billing adjustments
  double _discountValue = 0.0;
  bool _discountIsPercent = false;
  bool _enableRoundOff = true;

  // Bluetooth Printer State
  List<BluetoothInfo> _pairedPrinters = [];
  bool _printerConnected = false;
  String _connectedPrinterName = '';
  bool _scanningPrinters = false;

  @override
  void initState() {
    super.initState();
    _loadAllData();
    _initSpeech();
    _refreshPrinterStatus();
  }

  @override
  void dispose() {
    _manualInputCtrl.dispose();
    _rateSearchCtrl.dispose();
    _historySearchCtrl.dispose();
    super.dispose();
  }

  void _showSnack(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? Colors.red.shade700 : null,
      ),
    );
  }

  // ==================== STORAGE ====================

  Future<void> _loadAllData() async {
    final prefs = await SharedPreferences.getInstance();

    final settingsStr = prefs.getString(_kSettingsKey);
    final catStr = prefs.getString(_kCatalogKey);
    final histStr = prefs.getString(_kHistoryKey);
    final khataStr = prefs.getString(_kKhataKey);

    setState(() {
      if (settingsStr != null) {
        _settings = AppSettings.fromJson(
            Map<String, dynamic>.from(jsonDecode(settingsStr)));
      }
      if (catStr != null) {
        final decoded = jsonDecode(catStr) as List;
        _catalog = decoded
            .map((e) => KiranaItem.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      } else {
        _catalog = defaultKiranaCatalog();
      }
      if (histStr != null) {
        final decoded = jsonDecode(histStr) as List;
        _history = decoded
            .map((e) => SavedBill.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
      if (khataStr != null) {
        final decoded = jsonDecode(khataStr) as List;
        _customers = decoded
            .map((e) => CustomerKhata.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
    });
  }

  Future<void> _saveSettings() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kSettingsKey, jsonEncode(_settings.toJson()));
  }

  Future<void> _saveCatalog() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _kCatalogKey,
      jsonEncode(_catalog.map((e) => e.toJson()).toList()),
    );
  }

  Future<void> _saveHistory() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _kHistoryKey,
      jsonEncode(_history.map((e) => e.toJson()).toList()),
    );
  }

  Future<void> _saveKhata() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _kKhataKey,
      jsonEncode(_customers.map((e) => e.toJson()).toList()),
    );
  }

  // ==================== VOICE & AI ====================

  Future<void> _initSpeech() async {
    final micStatus = await Permission.microphone.request();
    if (!micStatus.isGranted) {
      if (mounted) setState(() => _speechReady = false);
      return;
    }
    final available = await _speech.initialize(
      onStatus: (status) {
        if (status == 'done' || status == 'notListening') {
          if (mounted) setState(() => _isListening = false);
        }
      },
      onError: (err) {
        if (mounted) {
          setState(() => _isListening = false);
          _showSnack('Mic error: ${err.errorMsg}', isError: true);
        }
      },
    );
    if (mounted) setState(() => _speechReady = available);
  }

  Future<void> _toggleListening() async {
    if (!_speechReady) {
      await _initSpeech();
      if (!_speechReady) {
        _showSnack('Microphone unavailable. Please grant mic permission.',
            isError: true);
        return;
      }
    }

    if (_isListening) {
      await _speech.stop();
      setState(() => _isListening = false);
      if (_liveTranscript.trim().isNotEmpty) {
        await _processVoiceText(_liveTranscript);
      }
    } else {
      setState(() {
        _liveTranscript = '';
        _isListening = true;
      });
      await _speech.listen(
        localeId: _localeId,
        listenFor: const Duration(seconds: 30),
        pauseFor: const Duration(seconds: 4),
        onResult: (result) {
          if (!mounted) return;
          setState(() => _liveTranscript = result.recognizedWords);
          if (result.finalResult && result.recognizedWords.trim().isNotEmpty) {
            setState(() => _isListening = false);
            _processVoiceText(result.recognizedWords);
          }
        },
      );
    }
  }

  Future<void> _processVoiceText(String text) async {
    final clean = text.trim();
    if (clean.isEmpty) return;

    List<BillLine> parsed = [];
    final canUseAi =
        _settings.useGeminiAi && _settings.geminiApiKey.trim().isNotEmpty;

    if (canUseAi) {
      setState(() => _isAiParsing = true);
      try {
        parsed = await GeminiVoiceService.parseOrder(
          spokenText: clean,
          catalog: _catalog,
          apiKey: _settings.geminiApiKey,
          model: _settings.geminiModel,
        );
      } catch (e) {
        _showSnack('AI unavailable, switched to offline parser.');
        parsed = KiranaVoiceParser.parse(clean, _catalog);
      } finally {
        if (mounted) setState(() => _isAiParsing = false);
      }
    } else {
      parsed = KiranaVoiceParser.parse(clean, _catalog);
    }

    if (parsed.isEmpty) {
      _showSnack('Could not recognize items. Please try again.');
      return;
    }

    setState(() {
      _currentBill.addAll(parsed);
      _liveTranscript = '';
    });
  }

  // ==================== BILL CALCULATIONS ====================

  double get _subtotal => double.parse(
        _currentBill
            .fold(0.0, (sum, item) => sum + item.total)
            .toStringAsFixed(2),
      );

  double get _discountAmount {
    if (_discountValue <= 0) return 0.0;
    final raw =
        _discountIsPercent ? (_subtotal * _discountValue / 100.0) : _discountValue;
    return double.parse(raw.clamp(0.0, _subtotal).toStringAsFixed(2));
  }

  double get _roundOffAmount {
    if (!_enableRoundOff) return 0.0;
    final raw = _subtotal - _discountAmount;
    return double.parse((raw.roundToDouble() - raw).toStringAsFixed(2));
  }

  double get _grandTotal {
    final raw = _subtotal - _discountAmount;
    if (_enableRoundOff) return raw.roundToDouble();
    return double.parse(raw.toStringAsFixed(2));
  }

  SavedBill _buildPreviewBill(String id,
      {String mode = 'Cash', CustomerKhata? customer}) {
    return SavedBill(
      id: id,
      createdAt: DateTime.now(),
      items: _currentBill
          .map((e) => BillLine(
                name: e.name,
                qty: e.qty,
                unit: e.unit,
                rate: e.rate,
                isAmountBased: e.isAmountBased,
                fixedAmount: e.fixedAmount,
                isUnknown: e.isUnknown,
              ))
          .toList(),
      subtotal: _subtotal,
      discount: _discountAmount,
      roundOff: _roundOffAmount,
      total: _grandTotal,
      paymentMode: mode,
      customerId: customer?.id,
      customerName: customer?.name,
    );
  }

  // ==================== PRINTER ACTIONS ====================

  Future<void> _refreshPrinterStatus() async {
    try {
      final status = await ThermalPrinterService.isConnected();
      if (mounted) setState(() => _printerConnected = status);
    } catch (_) {
      if (mounted) setState(() => _printerConnected = false);
    }
  }

  Future<void> _loadPairedPrinters() async {
    setState(() => _scanningPrinters = true);
    try {
      final devices = await ThermalPrinterService.getPairedDevices();
      if (mounted) {
        setState(() => _pairedPrinters = devices);
        if (devices.isEmpty) {
          _showSnack(
              'No paired Bluetooth printers found. Pair in Phone Settings first.');
        }
      }
    } catch (e) {
      _showSnack('Bluetooth error: $e', isError: true);
    } finally {
      if (mounted) setState(() => _scanningPrinters = false);
    }
  }

  Future<void> _connectPrinter(BluetoothInfo device) async {
    try {
      final ok = await ThermalPrinterService.connect(device.macAdress);
      if (mounted) {
        setState(() {
          _printerConnected = ok;
          _connectedPrinterName = ok ? device.name : '';
        });
      }
      _showSnack(
        ok ? 'Connected to ${device.name}' : 'Could not connect to printer.',
        isError: !ok,
      );
    } catch (e) {
      _showSnack('Connection failed: $e', isError: true);
    }
  }

  Future<void> _printSavedBill(SavedBill bill) async {
    final connected = await ThermalPrinterService.isConnected();
    if (!connected) {
      _showSnack('Connect a Bluetooth printer in Settings first.',
          isError: true);
      return;
    }
    try {
      final ok = await ThermalPrinterService.printBill(bill, _settings);
      _showSnack(ok ? 'Bill sent to printer.' : 'Printing failed.',
          isError: !ok);
    } catch (e) {
      _showSnack('Print error: $e', isError: true);
    }
  }

  // ==================== DIALOGS: BILL
