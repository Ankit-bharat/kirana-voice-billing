import 'dart:async';
import 'dart:convert';
import 'dart:math';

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

String fmtMoney(double value) => value == value.roundToDouble()
    ? value.toInt().toString()
    : value.toStringAsFixed(2);

String fmtDateTime(DateTime dt) {
  final d = dt.day.toString().padLeft(2, '0');
  final m = dt.month.toString().padLeft(2, '0');
  final h = dt.hour.toString().padLeft(2, '0');
  final min = dt.minute.toString().padLeft(2, '0');
  return '$d/$m/${dt.year} $h:$min';
}

bool isSameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

String sanitizeForThermalPrinter(String input) =>
    input.replaceAll('₹', 'Rs.').replaceAll(RegExp(r'[^\x20-\x7E]'), '').trim();

// ==================== DATA MODELS ====================

class AppSettings {
  String shopName;
  String shopAddress;
  String shopPhone;
  int paperWidth;
  bool useGeminiAi;
  String geminiApiKey;
  String geminiModel;
  bool continuousVoice;
  bool ignoreNoise;
  bool useOnDeviceStt;
  String voiceLocale;

  AppSettings({
    this.shopName = 'My Kirana Store',
    this.shopAddress = 'Main Market Road',
    this.shopPhone = '',
    this.paperWidth = 58,
    this.useGeminiAi = false,
    this.geminiApiKey = '',
    this.geminiModel = 'gemini-2.5-flash',
    this.continuousVoice = true,
    this.ignoreNoise = true,
    this.useOnDeviceStt = false,
    this.voiceLocale = '',
  });

  Map<String, dynamic> toJson() => {
        'shopName': shopName,
        'shopAddress': shopAddress,
        'shopPhone': shopPhone,
        'paperWidth': paperWidth,
        'useGeminiAi': useGeminiAi,
        'geminiApiKey': geminiApiKey,
        'geminiModel': geminiModel,
        'continuousVoice': continuousVoice,
        'ignoreNoise': ignoreNoise,
        'useOnDeviceStt': useOnDeviceStt,
        'voiceLocale': voiceLocale,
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
        continuousVoice: json['continuousVoice'] ?? true,
        ignoreNoise: json['ignoreNoise'] ?? true,
        useOnDeviceStt: json['useOnDeviceStt'] ?? false,
        voiceLocale: json['voiceLocale'] ?? '',
      );
}

class KiranaItem {
  String id;
  String name;
  List<String> aliases;
  String unit;
  double rate;

  KiranaItem({
    required this.id,
    required this.name,
    required this.aliases,
    required this.unit,
    required this.rate,
  });

  Map<String, dynamic> toJson() =>
      {'id': id, 'name': name, 'aliases': aliases, 'unit': unit, 'rate': rate};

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
    if (unit == 'kg' && qty > 0 && qty < 1) return '${(qty * 1000).round()} gm';
    if (unit == 'litre' && qty > 0 && qty < 1) return '${(qty * 1000).round()} ml';
    final cleanQty = qty == qty.roundToDouble()
        ? qty.toInt().toString()
        : qty.toStringAsFixed(2).replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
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
  String paymentMode;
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
  String type;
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
      sum += e.type == 'debit' ? e.amount : -e.amount;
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

// ==================== DEFAULT KIRANA CATALOG ====================

List<KiranaItem> defaultKiranaCatalog() => [
      KiranaItem(id: '1', name: 'Sugar', aliases: ['sugar', 'cheeni', 'chini', 'chiny', 'sini', 'shakkar', 'shakar', 'चीनी', 'शक्कर', 'चिनि'], unit: 'kg', rate: 44),
      KiranaItem(id: '2', name: 'Wheat Flour (Atta)', aliases: ['wheat flour', 'flour', 'atta', 'aata', 'ata', 'आटा', 'आता'], unit: 'kg', rate: 36),
      KiranaItem(id: '3', name: 'Rice', aliases: ['rice', 'basmati', 'chawal', 'chaval', 'chaawal', 'चावल'], unit: 'kg', rate: 65),
      KiranaItem(id: '4', name: 'Toor Dal', aliases: ['toor dal', 'tuar dal', 'arhar dal', 'arhar', 'arahar', 'toor', 'tur', 'dal', 'daal', 'तुअर दाल', 'अरहर दाल', 'अरहर', 'दाल'], unit: 'kg', rate: 160),
      KiranaItem(id: '5', name: 'Moong Dal', aliases: ['moong dal', 'mung dal', 'moong', 'mung', 'मूंग दाल', 'मूंग'], unit: 'kg', rate: 130),
      KiranaItem(id: '6', name: 'Mustard Oil', aliases: ['mustard oil', 'sarson oil', 'sarson tel', 'sarso tel', 'sarson', 'sarso', 'oil', 'tel', 'सरसों तेल', 'सरसों का तेल', 'तेल'], unit: 'litre', rate: 155),
      KiranaItem(id: '7', name: 'Refined Oil', aliases: ['refined oil', 'refined', 'fortune oil', 'fortune', 'रिफाइंड', 'रिफाइंड तेल'], unit: 'litre', rate: 135),
      KiranaItem(id: '8', name: 'Cumin Seeds (Jeera)', aliases: ['cumin', 'cumin seeds', 'jeera', 'jira', 'zeera', 'jeere', 'जीरा'], unit: 'kg', rate: 420),
      KiranaItem(id: '9', name: 'Turmeric Powder', aliases: ['turmeric', 'turmeric powder', 'haldi', 'haldee', 'हल्दी'], unit: 'kg', rate: 260),
      KiranaItem(id: '10', name: 'Red Chilli Powder', aliases: ['chilli', 'chili', 'red chilli', 'lal mirch', 'mirch', 'mirchi', 'लाल मिर्च', 'मिर्च', 'मिर्ची'], unit: 'kg', rate: 320),
      KiranaItem(id: '11', name: 'Coriander Powder', aliases: ['coriander', 'coriander powder', 'dhaniya', 'dhania', 'dhaniye', 'धनिया'], unit: 'kg', rate: 220),
      KiranaItem(id: '12', name: 'Salt (Tata)', aliases: ['salt', 'tata salt', 'namak', 'namakh', 'नमक', 'टाटा नमक'], unit: 'packet', rate: 28),
      KiranaItem(id: '13', name: 'Tea Leaves', aliases: ['tea', 'tea leaves', 'chai patti', 'chai', 'patti', 'चाय पत्ती', 'चाय'], unit: 'kg', rate: 460),
      KiranaItem(id: '14', name: 'Maggi Noodles', aliases: ['maggi', 'maggie', 'magi', 'noodles', 'मैगी', 'मैग्गी'], unit: 'packet', rate: 14),
      KiranaItem(id: '15', name: 'Parle-G Biscuit', aliases: ['parle g', 'parle ji', 'parleg', 'biscuit', 'biskut', 'बिस्किट', 'पार्ले जी'], unit: 'packet', rate: 10),
      KiranaItem(id: '16', name: 'Milk', aliases: ['milk', 'amul milk', 'doodh', 'dudh', 'dud', 'दूध'], unit: 'litre', rate: 66),
      KiranaItem(id: '17', name: 'Gram Flour (Besan)', aliases: ['gram flour', 'besan', 'beshan', 'बेसन'], unit: 'kg', rate: 95),
      KiranaItem(id: '18', name: 'Flattened Rice (Poha)', aliases: ['flattened rice', 'poha', 'pova', 'पोहा'], unit: 'kg', rate: 55),
      KiranaItem(id: '19', name: 'Bath Soap', aliases: ['soap', 'bath soap', 'sabun', 'saabun', 'lux', 'lifebuoy', 'साबुन'], unit: 'piece', rate: 35),
      KiranaItem(id: '20', name: 'Detergent Powder', aliases: ['detergent', 'washing powder', 'surf excel', 'surf', 'sarf', 'सर्फ', 'डिटर्जेंट'], unit: 'kg', rate: 140),
    ];

// ==================== SMART STREAMING VOICE PARSER ====================

class _MatchedSpan {
  final int start;
  final int end;
  final KiranaItem item;
  _MatchedSpan(this.start, this.end, this.item);
}

class KiranaVoiceParser {
  static const _unitTokens = {'kg', 'gm', 'g', 'litre', 'ml', 'packet', 'piece'};
  static const _rupeeMarkers = {'rs', 'ka', 'ki', 'ke', 'wala', 'wali', 'का', 'की', 'के'};
  static const _skipWords = {
    'bhaiya', 'bhai', 'didi', 'uncle', 'yaar', 'haan', 'han', 'nahi', 'accha', 'achha',
    'theek', 'thik', 'ruko', 'hello', 'suno', 'dena', 'dijiye', 'dedo', 'likho', 'likh',
    'jodo', 'jodna', 'chahiye', 'please', 'worth', 'total', 'price', 'rate', 'sorry',
    'thank', 'thanks', 'okay', 'check', 'ready', 'minute', 'wait', 'plus', 'and', 'aur',
    'bhayia', 'भैया', 'भाई', 'अच्छा', 'ठीक', 'रुको', 'सुनो', 'देना', 'दीजिए', 'देदो',
    'लिखो', 'लिखना', 'जोड़ो', 'चाहिए', 'और', 'वाला', 'वाली', 'कृपया',
  };

  static String _normalizeText(String input) {
    String text = input.toLowerCase().trim();
    text = text.replaceAll('₹', ' rs ');
    text = text.replaceAll(RegExp(r'[,;\?!।\-–—\(\)\[\]"]+'), ' ');
    text = text.replaceAll(RegExp(r'(?<!\d)\.(?!\d)'), ' ');

    const hindiDigits = {'०': '0', '१': '1', '२': '2', '३': '3', '४': '4', '५': '5', '६': '6', '७': '7', '८': '8', '९': '9'};
    hindiDigits.forEach((k, v) => text = text.replaceAll(k, v));

    text = text.replaceAllMapped(
      RegExp(r'(\d+(?:\.\d+)?)\s*(kg|kilo|gm|gram|g|litre|liter|ltr|ml|packet|pkt|piece|pcs|pc|rs|किलो|ग्राम|लीटर|पैकेट|पीस|रुपये|रुपए)(?=\s|$)'),
      (m) => ' ${m[1]} ${m[2]} ',
    );
    text = text.replaceAllMapped(
      RegExp(r'(?:^|\s)rs(\d+(?:\.\d+)?)(?=\s|$)'),
      (m) => ' rs ${m[1]} ',
    );

    final replacements = <RegExp, String>{
      RegExp(r'(?:^|\s)(dhai|ढाई)\s*(?:sau|सौ)\s*(?:gram|gm|g|ग्राम)(?=\s|$)'): ' 250 gm ',
      RegExp(r'(?:^|\s)(paanch|panch|पांच|पाँच)\s*(?:sau|सौ)\s*(?:gram|gm|g|ग्राम)(?=\s|$)'): ' 500 gm ',
      RegExp(r'(?:^|\s)(dedh|डेढ़|डेढ)\s*(?:sau|सौ)\s*(?:gram|gm|g|ग्राम)(?=\s|$)'): ' 150 gm ',
      RegExp(r'(?:^|\s)(do|two|दो)\s*(?:sau|सौ)(?=\s|$)'): ' 200 ',
      RegExp(r'(?:^|\s)(teen|three|तीन)\s*(?:sau|सौ)(?=\s|$)'): ' 300 ',
      RegExp(r'(?:^|\s)(char|chaar|four|चार)\s*(?:sau|सौ)(?=\s|$)'): ' 400 ',
      RegExp(r'(?:^|\s)(paanch|panch|five|पांच|पाँच)\s*(?:sau|सौ)(?=\s|$)'): ' 500 ',
      RegExp(r'(?:^|\s)(sadhe|sade|साढ़े|साढे)\s*(do|2|दो)(?=\s|$)'): ' 2.5 ',
      RegExp(r'(?:^|\s)(sadhe|sade|साढ़े|साढे)\s*(teen|3|तीन)(?=\s|$)'): ' 3.5 ',
      RegExp(r'(?:^|\s)(sadhe|sade|साढ़े|साढे)\s*(char|chaar|4|चार)(?=\s|$)'): ' 4.5 ',
      RegExp(r'(?:^|\s)(sadhe|sade|साढ़े|साढे)\s*(paanch|panch|5|पांच|पाँच)(?=\s|$)'): ' 5.5 ',
      RegExp(r'(?:^|\s)(sawa|सवा)\s*(kilo|kg|किलो)(?=\s|$)'): ' 1.25 kg ',
      RegExp(r'(?:^|\s)(sawa|सवा)\s*(litre|liter|ltr|लीटर|लिटर)(?=\s|$)'): ' 1.25 litre ',
      RegExp(r'(?:^|\s)(dhai|ढाई)\s*(kilo|kg|किलो)(?=\s|$)'): ' 2.5 kg ',
      RegExp(r'(?:^|\s)(dhai|ढाई)\s*(litre|liter|ltr|लीटर|लिटर)(?=\s|$)'): ' 2.5 litre ',
      RegExp(r'(?:^|\s)(dedh|डेढ़|डेढ)\s*(kilo|kg|किलो)(?=\s|$)'): ' 1.5 kg ',
      RegExp(r'(?:^|\s)(dedh|डेढ़|डेढ)\s*(litre|liter|ltr|लीटर|लिटर)(?=\s|$)'): ' 1.5 litre ',
      RegExp(r'(?:^|\s)(paun|pauna|पौन|पौना)\s*(kilo|kg|किलो)(?=\s|$)'): ' 0.75 kg ',
      RegExp(r'(?:^|\s)(half|aadha|adha|आधा|आधी)\s*(kilo|kg|किलो)(?=\s|$)'): ' 0.5 kg ',
      RegExp(r'(?:^|\s)(half|aadha|adha|आधा|आधी)\s*(litre|liter|ltr|लीटर|लिटर)(?=\s|$)'): ' 0.5 litre ',
      RegExp(r'(?:^|\s)(quarter\s*kilo|quarter\s*kg|ek\s*paav|ek\s*pav|paav|pav|एक\s*पाव|पाव)(?=\s|$)'): ' 0.25 kg ',
      RegExp(r'(?:^|\s)(half|aadha|आधा)\s*(dozen|darjan|दर्जन)(?=\s|$)'): ' 6 piece ',
      RegExp(r'(?:^|\s)(one|ek|एक)\s*(dozen|darjan|दर्जन)(?=\s|$)'): ' 12 piece ',
      RegExp(r'(?:^|\s)(dhai|ढाई)(?=\s|$)'): ' 2.5 ',
      RegExp(r'(?:^|\s)(dedh|डेढ़|डेढ)(?=\s|$)'): ' 1.5 ',
      RegExp(r'(?:^|\s)(sawa|सवा)(?=\s|$)'): ' 1.25 ',
      RegExp(r'(?:^|\s)(sau|hundred|सौ)(?=\s|$)'): ' 100 ',
      RegExp(r'(?:^|\s)(nabbe|ninety|नब्बे)(?=\s|$)'): ' 90 ',
      RegExp(r'(?:^|\s)(assi|eighty|अस्सी)(?=\s|$)'): ' 80 ',
      RegExp(r'(?:^|\s)(sattar|seventy|सत्तर)(?=\s|$)'): ' 70 ',
      RegExp(r'(?:^|\s)(saath|sixty|साठ)(?=\s|$)'): ' 60 ',
      RegExp(r'(?:^|\s)(pachaas|pachas|fifty|पचास)(?=\s|$)'): ' 50 ',
      RegExp(r'(?:^|\s)(chalis|forty|चालीस)(?=\s|$)'): ' 40 ',
      RegExp(r'(?:^|\s)(tees|thirty|तीस)(?=\s|$)'): ' 30 ',
      RegExp(r'(?:^|\s)(pachees|twenty\s*five|पच्चीस)(?=\s|$)'): ' 25 ',
      RegExp(r'(?:^|\s)(bees|twenty|बीस)(?=\s|$)'): ' 20 ',
      RegExp(r'(?:^|\s)(pandrah|fifteen|पंद्रह|पन्द्रह)(?=\s|$)'): ' 15 ',
      RegExp(r'(?:^|\s)(barah|twelve|बारह)(?=\s|$)'): ' 12 ',
      RegExp(r'(?:^|\s)(das|dus|ten|दस)(?=\s|$)'): ' 10 ',
      RegExp(r'(?:^|\s)(nau|nine|नौ)(?=\s|$)'): ' 9 ',
      RegExp(r'(?:^|\s)(aath|eight|आठ)(?=\s|$)'): ' 8 ',
      RegExp(r'(?:^|\s)(saat|seven|सात)(?=\s|$)'): ' 7 ',
      RegExp(r'(?:^|\s)(chhe|che|six|छह|छः)(?=\s|$)'): ' 6 ',
      RegExp(r'(?:^|\s)(paanch|panch|five|पांच|पाँच)(?=\s|$)'): ' 5 ',
      RegExp(r'(?:^|\s)(char|chaar|four|चार)(?=\s|$)'): ' 4 ',
      RegExp(r'(?:^|\s)(teen|three|तीन)(?=\s|$)'): ' 3 ',
      RegExp(r'(?:^|\s)(do|two|दो)(?=\s|$)'): ' 2 ',
      RegExp(r'(?:^|\s)(ek|one|एक)(?=\s|$)'): ' 1 ',
      RegExp(r'(?:^|\s)(half|aadha|adha|आधा|आधी)(?=\s|$)'): ' 0.5 ',
      RegExp(r'(?:^|\s)(rupaye|rupya|rupee|rupees|रुपये|रुपए|रूपए)(?=\s|$)'): ' rs ',
      RegExp(r'(?:^|\s)(kiloo|kilo|kgs|किलो)(?=\s|$)'): ' kg ',
      RegExp(r'(?:^|\s)(grams|gram|gms|ग्राम)(?=\s|$)'): ' gm ',
      RegExp(r'(?:^|\s)(litres|liters|liter|ltrs|ltr|लीटर|लिटर)(?=\s|$)'): ' litre ',
      RegExp(r'(?:^|\s)(एमएल)(?=\s|$)'): ' ml ',
      RegExp(r'(?:^|\s)(packets|packet|pkt|packs|pack|पैकेट)(?=\s|$)'): ' packet ',
      RegExp(r'(?:^|\s)(pieces|piece|pcs|pc|नग|पीस)(?=\s|$)'): ' piece ',
    };

    replacements.forEach((pattern, rep) => text = text.replaceAll(pattern, rep));
    return text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static int _levenshtein(String a, String b) {
    if (a == b) return 0;
    if (a.isEmpty) return b.length;
    if (b.isEmpty) return a.length;
    final prev = List<int>.generate(b.length + 1, (i) => i);
    final curr = List<int>.filled(b.length + 1, 0);
    for (int i = 1; i <= a.length; i++) {
      curr[0] = i;
      for (int j = 1; j <= b.length; j++) {
        final cost = a[i - 1] == b[j - 1] ? 0 : 1;
        curr[j] = min(min(curr[j - 1] + 1, prev[j] + 1), prev[j - 1] + cost);
      }
      for (int j = 0; j <= b.length; j++) {
        prev[j] = curr[j];
      }
    }
    return prev[b.length];
  }

  static List<String> _itemTerms(KiranaItem item) {
    final baseName = item.name.split('(').first.trim().toLowerCase().replaceAll('-', ' ');
    return <String>{
      item.name.toLowerCase().replaceAll('-', ' '),
      baseName,
      ...item.aliases.map((a) => a.toLowerCase().replaceAll('-', ' ').trim()),
    }.where((s) => s.isNotEmpty).toList();
  }

  static bool _isNum(String tok) => double.tryParse(tok) != null;

  static KiranaItem? _matchPhrase(String phrase, List<KiranaItem> catalog, {bool allowFuzzy = false}) {
    for (final item in catalog) {
      if (_itemTerms(item).contains(phrase)) return item;
    }
    if (!allowFuzzy || phrase.length < 4 || phrase.contains(' ')) return null;
    if (_skipWords.contains(phrase) || _unitTokens.contains(phrase) || _rupeeMarkers.contains(phrase) || _isNum(phrase)) {
      return null;
    }

    KiranaItem? best;
    int bestDist = 99;
    final maxDist = phrase.length >= 6 ? 2 : 1;

    for (final item in catalog) {
      for (final term in _itemTerms(item)) {
        if (term.contains(' ') || term.length < 4) continue;
        if ((term.length - phrase.length).abs() > maxDist) continue;
        final d = _levenshtein(phrase, term);
        if (d <= maxDist && d < bestDist) {
          bestDist = d;
          best = item;
        }
      }
    }
    return best;
  }

  static BillLine _buildLineFromGap(KiranaItem item, List<String> gap, {required bool pickFirst}) {
    double? amount;
    double? qty;
    String? unit;

    final indices = pickFirst
        ? List<int>.generate(gap.length, (i) => i)
        : List<int>.generate(gap.length, (i) => gap.length - 1 - i);

    for (final i in indices) {
      final tok = gap[i];
      if (!_isNum(tok)) continue;
      final val = double.tryParse(tok);
      if (val == null || val <= 0) continue;

      final prev = i > 0 ? gap[i - 1] : '';
      final next = i + 1 < gap.length ? gap[i + 1] : '';

      final isPrevRs = prev == 'rs';
      final isNextRs = _rupeeMarkers.contains(next) && !_unitTokens.contains(prev);
      if ((isPrevRs || isNextRs) && val <= 50000) {
        amount = val;
        break;
      }

      if (qty == null) {
        final candUnit = _unitTokens.contains(next) ? next : null;
        final maxValid = (candUnit == 'gm' || candUnit == 'ml') ? 10000.0 : 1000.0;
        if (val <= maxValid) {
          qty = val;
          unit = candUnit;
        }
      }
    }

    if (amount != null) {
      return BillLine(
        name: item.name,
        qty: 1.0,
        unit: item.unit,
        rate: amount,
        isAmountBased: true,
        fixedAmount: amount,
      );
    }

    double finalQty = qty ?? 1.0;
    String finalUnit = item.unit;
    if (unit == 'gm' && item.unit == 'kg') {
      finalQty = finalQty / 1000.0;
    } else if (unit == 'ml' && item.unit == 'litre') {
      finalQty = finalQty / 1000.0;
    } else if (unit != null && unit != 'gm' && unit != 'ml' && unit != 'g') {
      finalUnit = unit;
    }

    return BillLine(name: item.name, qty: finalQty, unit: finalUnit, rate: item.rate);
  }

  static ({List<BillLine> items, List<String> ignored}) parse(
    String rawSpeech,
    List<KiranaItem> catalog, {
    bool strictCatalogOnly = false,
  }) {
    final normalized = _normalizeText(rawSpeech);
    if (normalized.isEmpty) return (items: [], ignored: []);

    final chunks = normalized
        .split(RegExp(r'\s+(?:aur|and|और|plus)\s+|\n'))
        .map((c) => c.trim())
        .where((c) => c.isNotEmpty)
        .toList();

    final List<BillLine> items = [];
    final List<String> ignored = [];

    for (final chunk in chunks) {
      final tokens = chunk.split(' ').where((t) => t.isNotEmpty).toList();
      if (tokens.isEmpty) continue;

      final List<_MatchedSpan> spans = [];
      int i = 0;
      while (i < tokens.length) {
        _MatchedSpan? found;
        final maxLen = min(3, tokens.length - i);
        for (int len = maxLen; len >= 1; len--) {
          final slice = tokens.sublist(i, i + len);
          if (slice.every((t) => _isNum(t) || _unitTokens.contains(t) || _rupeeMarkers.contains(t) || _skipWords.contains(t))) {
            continue;
          }
          final phrase = slice.join(' ');
          final matched = _matchPhrase(phrase, catalog, allowFuzzy: false);
          if (matched != null) {
            found = _MatchedSpan(i, i + len, matched);
            break;
          }
        }
        if (found == null) {
          final tok = tokens[i];
          final fuzzy = _matchPhrase(tok, catalog, allowFuzzy: true);
          if (fuzzy != null) found = _MatchedSpan(i, i + 1, fuzzy);
        }
        if (found != null) {
          spans.add(found);
          i = found.end;
        } else {
          i++;
        }
      }

      if (spans.isEmpty) {
        final meaningful = tokens
            .where((t) => !_skipWords.contains(t) && !_isNum(t) && !_unitTokens.contains(t) && !_rupeeMarkers.contains(t))
            .toList();
        if (strictCatalogOnly) {
          if (meaningful.isNotEmpty) ignored.add(chunk);
        } else if (meaningful.isNotEmpty) {
          final fallbackLine = _buildFallbackUnknown(tokens);
          if (fallbackLine != null) items.add(fallbackLine);
        }
        continue;
      }

      final firstSpan = spans.first;
      final beforeFirst = tokens.sublist(0, firstSpan.start);
      final afterFirstEnd = spans.length > 1 ? spans[1].start : tokens.length;
      final afterFirst = tokens.sublist(firstSpan.end, afterFirstEnd);

      final hasLeadingQty = beforeFirst.any((t) => _isNum(t));
      final hasTrailingQty = !hasLeadingQty && afterFirst.any((t) => _isNum(t));

      for (int s = 0; s < spans.length; s++) {
        final sp = spans[s];
        List<String> gap;
        if (hasTrailingQty) {
          final endIdx = s + 1 < spans.length ? spans[s + 1].start : tokens.length;
          gap = tokens.sublist(sp.end, endIdx);
        } else {
          final startIdx = s > 0 ? spans[s - 1].end : 0;
          gap = tokens.sublist(startIdx, sp.start);
        }
        items.add(_buildLineFromGap(sp.item, gap, pickFirst: hasTrailingQty));
      }

      final usedMask = List<bool>.filled(tokens.length, false);
      for (final sp in spans) {
        for (int k = sp.start; k < sp.end; k++) {
          usedMask[k] = true;
        }
      }
      final leftover = <String>[];
      for (int k = 0; k < tokens.length; k++) {
        final tok = tokens[k];
        if (!usedMask[k] && !_isNum(tok) && !_unitTokens.contains(tok) && !_rupeeMarkers.contains(tok) && !_skipWords.contains(tok)) {
          leftover.add(tok);
        }
      }
      if (leftover.isNotEmpty) ignored.add(leftover.join(' '));
    }

    return (items: items, ignored: ignored);
  }

  static BillLine? _buildFallbackUnknown(List<String> tokens) {
    final nameWords = <String>[];
    double? amount;
    double? qty;
    String? unit;

    for (int i = 0; i < tokens.length; i++) {
      final tok = tokens[i];
      if (_skipWords.contains(tok)) continue;
      if (_isNum(tok)) {
        final val = double.tryParse(tok) ?? 0;
        final prev = i > 0 ? tokens[i - 1] : '';
        final next = i + 1 < tokens.length ? tokens[i + 1] : '';
        if (prev == 'rs' || (_rupeeMarkers.contains(next) && !_unitTokens.contains(prev))) {
          amount = val;
        } else if (qty == null) {
          qty = val;
          if (_unitTokens.contains(next)) unit = next;
        }
      } else if (!_unitTokens.contains(tok) && !_rupeeMarkers.contains(tok)) {
        nameWords.add(tok);
      }
    }

    if (nameWords.isEmpty) return null;
    final cleanName = nameWords.map((w) => w.isEmpty ? w : w[0].toUpperCase() + w.substring(1)).join(' ');
    if (amount != null && amount > 0) {
      return BillLine(name: cleanName, qty: 1, unit: 'item', rate: amount, isAmountBased: true, fixedAmount: amount, isUnknown: true);
    }
    return BillLine(name: cleanName, qty: qty ?? 1, unit: unit ?? 'piece', rate: 0, isUnknown: true);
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
        .map((e) => {'name': e.name, 'aliases': e.aliases.take(6).toList(), 'unit': e.unit, 'rate': e.rate})
        .toList();

    final prompt = '''
You are a grocery store billing parser for an Indian kirana shop.
Convert the spoken order into a JSON array of bill items using the provided Master Rate List.
Rules:
1. Understand English, Hinglish, and Hindi fractions (half kg = 0.5 kg, quarter/paav = 0.25 kg, sawa = 1.25, dedh = 1.5, dhai = 2.5, paun = 0.75, dozen = 12 piece).
2. Convert gm to kg and ml to litre if the catalog unit is kg or litre.
3. For rupee-based orders (like "50 rupees turmeric" or "50 ka haldi"), set "isAmountBased": true, "fixedAmount": 50, "qty": 1, "rate": 50.
4. Match items against the catalog using name or aliases. Keep the catalog's English "name", "unit", and "rate".
5. Ignore market background noise or greetings that are not grocery items.
6. Return ONLY a valid JSON array with no extra text.
Schema per object:
{"name": string, "qty": number, "unit": string, "rate": number, "isAmountBased": boolean, "fixedAmount": number|null, "isUnknown": boolean}
Master Rate List:
${jsonEncode(compactCatalog)}
Spoken Order:
"$spokenText"
''';

    final uri = Uri(
      scheme: 'https',
      host: 'generativelanguage' '.googleapis' '.com',
      path: '/v1beta/models/${model.trim()}:generateContent',
      query: 'key=${Uri.encodeQueryComponent(apiKey.trim())}',
    );

    final response = await http
        .post(
          uri,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'contents': [
              {'parts': [{'text': prompt}]}
            ],
            'generationConfig': {'temperature': 0.1, 'responseMimeType': 'application/json'}
          }),
        )
        .timeout(const Duration(seconds: 15));

    if (response.statusCode != 200) throw Exception('Gemini API error (${response.statusCode})');
    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    final candidates = decoded['candidates'] as List?;
    if (candidates == null || candidates.isEmpty) throw Exception('Empty AI response');

    String rawText = candidates[0]['content']['parts'][0]['text']?.toString() ?? '[]';
    rawText = rawText
        .replaceAll(RegExp(r'^```json\s*'), '')
        .replaceAll(RegExp(r'^```\s*'), '')
        .replaceAll(RegExp(r'\s*```$'), '')
        .trim();

    final parsedList = jsonDecode(rawText) as List;
    return parsedList.map((e) => BillLine.fromJson(Map<String, dynamic>.from(e))).toList();
  }
}

// ==================== CSV IMPORT / EXPORT HELPER ====================

class CsvCatalogHelper {
  static String exportToCsv(List<KiranaItem> catalog) {
    final sb = StringBuffer()..writeln('Name,Aliases,Unit,Rate');
    for (final item in catalog) {
      sb.writeln('${_escapeCsv(item.name)},${_escapeCsv(item.aliases.join('|'))},${_escapeCsv(item.unit)},${fmtMoney(item.rate)}');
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

  static ({int added, int updated, int skipped}) mergeCsvIntoCatalog(String csvText, List<KiranaItem> catalog) {
    final lines = csvText.split(RegExp(r'\r?\n')).map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
    int added = 0, updated = 0, skipped = 0;

    for (int i = 0; i < lines.length; i++) {
      final cols = _parseCsvLine(lines[i]);
      if (cols.length < 3) {
        skipped++;
        continue;
      }
      if (i == 0 && cols[0].toLowerCase() == 'name') continue;

      final name = cols[0].trim();
      final aliasStr = cols.length >= 4 ? cols[1].trim() : '';
      final unitRaw = cols.length >= 4 ? cols[2].trim() : cols[1].trim();
      final rateRaw = cols.length >= 4 ? cols[3].trim() : cols[2].trim();

      final rate = double.tryParse(rateRaw.replaceAll(RegExp(r'[^0-9.]'), ''));
      if (name.isEmpty || rate == null || rate <= 0) {
        skipped++;
        continue;
      }

      final unit = _normalizeUnit(unitRaw);
      final aliases = aliasStr.split(RegExp(r'[|;]')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
      final existingIndex = catalog.indexWhere((item) => item.name.toLowerCase() == name.toLowerCase());

      if (existingIndex >= 0) {
        catalog[existingIndex].unit = unit;
        catalog[existingIndex].rate = rate;
        if (aliases.isNotEmpty) {
          catalog[existingIndex].aliases = <String>{...catalog[existingIndex].aliases, ...aliases}.toList();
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
    final statuses = await [Permission.bluetoothConnect, Permission.bluetoothScan].request();
    return (statuses[Permission.bluetoothConnect]?.isGranted ?? true) &&
        (statuses[Permission.bluetoothScan]?.isGranted ?? true);
  }

  static Future<List<BluetoothInfo>> getPairedDevices() async {
    await requestBluetoothPermissions();
    return PrintBluetoothThermal.pairedBluetooths;
  }

  static Future<bool> isConnected() => PrintBluetoothThermal.connectionStatus;

  static Future<bool> connect(String macAddress) async {
    await requestBluetoothPermissions();
    return PrintBluetoothThermal.connect(macPrinterAddress: macAddress);
  }

  static Future<bool> disconnect() => PrintBluetoothThermal.disconnect;

  static Future<bool> printBill(SavedBill bill, AppSettings settings) async {
    if (!await isConnected()) return false;
    final profile = await CapabilityProfile.load();
    final generator = Generator(settings.paperWidth == 80 ? PaperSize.mm80 : PaperSize.mm58, profile);
    List<int> bytes = [];

    bytes += generator.text(
      sanitizeForThermalPrinter(settings.shopName),
      styles: const PosStyles(align: PosAlign.center, bold: true, height: PosTextSize.size2, width: PosTextSize.size1),
    );
    if (settings.shopAddress.trim().isNotEmpty) {
      bytes += generator.text(sanitizeForThermalPrinter(settings.shopAddress), styles: const PosStyles(align: PosAlign.center));
    }
    if (settings.shopPhone.trim().isNotEmpty) {
      bytes += generator.text('Ph: ${sanitizeForThermalPrinter(settings.shopPhone)}', styles: const PosStyles(align: PosAlign.center));
    }

    bytes += generator.hr();
    bytes += generator.text('Bill: ${bill.id}  ${fmtDateTime(bill.createdAt)}');
    if (bill.customerName != null && bill.customerName!.trim().isNotEmpty) {
      bytes += generator.text('Customer: ${sanitizeForThermalPrinter(bill.customerName!)}');
    }
    bytes += generator.text('Mode: ${bill.paymentMode}');
    bytes += generator.hr();

    bytes += generator.row([
      PosColumn(text: 'Item', width: 5, styles: const PosStyles(bold: true)),
      PosColumn(text: 'Qty', width: 3, styles: const PosStyles(bold: true)),
      PosColumn(text: 'Amt', width: 4, styles: const PosStyles(align: PosAlign.right, bold: true)),
    ]);
    bytes += generator.hr();

    final maxNameLen = settings.paperWidth == 80 ? 22 : 13;
    for (final line in bill.items) {
      final cleanName = sanitizeForThermalPrinter(line.name);
      final shortName = cleanName.length > maxNameLen ? '${cleanName.substring(0, maxNameLen - 1)}.' : cleanName;
      final qtyStr = sanitizeForThermalPrinter(line.isAmountBased ? 'Amt' : line.qtyDisplay);
      bytes += generator.row([
        PosColumn(text: shortName, width: 5),
        PosColumn(text: qtyStr, width: 3),
        PosColumn(text: 'Rs.${fmtMoney(line.total)}', width: 4, styles: const PosStyles(align: PosAlign.right)),
      ]);
    }

    bytes += generator.hr();
    if (bill.discount > 0 || bill.roundOff != 0) {
      bytes += generator.row([
        PosColumn(text: 'Subtotal', width: 7),
        PosColumn(text: 'Rs.${fmtMoney(bill.subtotal)}', width: 5, styles: const PosStyles(align: PosAlign.right)),
      ]);
    }
    if (bill.discount > 0) {
      bytes += generator.row([
        PosColumn(text: 'Discount', width: 7),
        PosColumn(text: '-Rs.${fmtMoney(bill.discount)}', width: 5, styles: const PosStyles(align: PosAlign.right)),
      ]);
    }
    if (bill.roundOff != 0) {
      final sign = bill.roundOff > 0 ? '+' : '';
      bytes += generator.row([
        PosColumn(text: 'Round Off', width: 7),
        PosColumn(text: '$sign${bill.roundOff.toStringAsFixed(2)}', width: 5, styles: const PosStyles(align: PosAlign.right)),
      ]);
    }
    bytes += generator.row([
      PosColumn(text: 'TOTAL', width: 6, styles: const PosStyles(bold: true, height: PosTextSize.size2)),
      PosColumn(text: 'Rs.${fmtMoney(bill.total)}', width: 6, styles: const PosStyles(align: PosAlign.right, bold: true, height: PosTextSize.size2)),
    ]);

    bytes += generator.hr();
    bytes += generator.text('Thank you! Visit again.', styles: const PosStyles(align: PosAlign.center));
    bytes += generator.feed(3);
    bytes += generator.cut();
    return PrintBluetoothThermal.writeBytes(bytes);
  }

  static Future<bool> printTestReceipt(AppSettings settings) => printBill(
        SavedBill(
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
        ),
        settings,
      );
}

// ==================== WHATSAPP HELPER ====================

class WhatsAppHelper {
  static String _cleanIndianPhone(String raw) {
    final digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
    return digits.length == 10 ? '91$digits' : digits;
  }

  static Future<bool> shareBill({required SavedBill bill, required AppSettings settings, String? phone}) {
    final sb = StringBuffer()..writeln('*${settings.shopName}*');
    if (settings.shopAddress.trim().isNotEmpty) sb.writeln(settings.shopAddress);
    sb.writeln('Bill No: ${bill.id} | ${fmtDateTime(bill.createdAt)}');
    if (bill.customerName != null && bill.customerName!.isNotEmpty) sb.writeln('Customer: ${bill.customerName}');
    sb.writeln('----------------------------');
    for (int i = 0; i < bill.items.length; i++) {
      final line = bill.items[i];
      sb.writeln('${i + 1}. ${line.name} (${line.qtyDisplay}) = Rs.${fmtMoney(line.total)}');
    }
    sb.writeln('----------------------------');
    if (bill.discount > 0) {
      sb.writeln('Subtotal: Rs.${fmtMoney(bill.subtotal)}');
      sb.writeln('Discount: -Rs.${fmtMoney(bill.discount)}');
    }
    if (bill.roundOff != 0) sb.writeln('Round Off: ${bill.roundOff > 0 ? '+' : ''}${bill.roundOff.toStringAsFixed(2)}');
    sb.writeln('*TOTAL: Rs.${fmtMoney(bill.total)}* (${bill.paymentMode})');
    sb.writeln('Thank you! Visit again.');
    return _launchWhatsApp(sb.toString(), phone: phone);
  }

  static Future<bool> sendKhataReminder({required CustomerKhata customer, required AppSettings settings}) {
    final msg = 'Hello ${customer.name},\n'
        'This is a gentle reminder from *${settings.shopName}*.\n'
        'Your current pending Khata balance is *Rs.${fmtMoney(customer.balance)}*.\n'
        'Kindly pay at your convenience. Thank you!';
    return _launchWhatsApp(msg, phone: customer.phone);
  }

  static Future<bool> _launchWhatsApp(String text, {String? phone}) async {
    final cleanPhone = phone != null ? _cleanIndianPhone(phone) : '';
    final encodedText = Uri.encodeComponent(text);
    final url = Uri(
      scheme: 'https',
      host: 'wa' '.me',
      path: cleanPhone.isNotEmpty ? '/$cleanPhone' : '/',
      query: 'text=$encodedText',
    );
    if (await canLaunchUrl(url)) {
      return launchUrl(url, mode: LaunchMode.externalApplication);
    }
    return false;
  }
}
// END_OF_PART_1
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
  final SpeechToText _speech = SpeechToText();
  bool _speechReady = false;
  bool _isListening = false;
  bool _userStoppedListening = true;
  bool _chunkActive = false;
  bool _isAiParsing = false;
  int _listenSessionId = 0;
  int _consecutiveErrors = 0;
  Timer? _restartTimer;

  String _localeId = 'hi_IN';
  String _liveTranscript = '';
  String _lastRawWords = '';
  String _lastCommittedTranscript = '';
  String _lastIgnoredNoise = '';
  DateTime? _activeItemStableAt;
  double _soundLevel = 0.0;

  final TextEditingController _manualInputCtrl = TextEditingController();
  final TextEditingController _rateSearchCtrl = TextEditingController();
  final TextEditingController _historySearchCtrl = TextEditingController();

  AppSettings _settings = AppSettings();
  List<KiranaItem> _catalog = [];
  List<BillLine> _currentBill = [];
  List<BillLine> _activeUtteranceItems = [];
  List<SavedBill> _history = [];
  List<CustomerKhata> _customers = [];

  double _discountValue = 0.0;
  bool _discountIsPercent = false;
  bool _enableRoundOff = true;

  List<BluetoothInfo> _pairedPrinters = [];
  bool _printerConnected = false;
  String _connectedPrinterName = '';
  bool _scanningPrinters = false;

  List<BillLine> get _allDisplayedItems => [..._currentBill, ..._activeUtteranceItems];

  @override
  void initState() {
    super.initState();
    _loadAllData();
    _initSpeech();
    _refreshPrinterStatus();
  }

  @override
  void dispose() {
    _userStoppedListening = true;
    _restartTimer?.cancel();
    _speech.stop();
    _manualInputCtrl.dispose();
    _rateSearchCtrl.dispose();
    _historySearchCtrl.dispose();
    super.dispose();
  }

  void _showSnack(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: isError ? Colors.red.shade700 : null),
    );
  }

  Future<void> _loadAllData() async {
    final prefs = await SharedPreferences.getInstance();
    final settingsStr = prefs.getString(_kSettingsKey);
    final catStr = prefs.getString(_kCatalogKey);
    final histStr = prefs.getString(_kHistoryKey);
    final khataStr = prefs.getString(_kKhataKey);
    setState(() {
      if (settingsStr != null) {
        _settings = AppSettings.fromJson(Map<String, dynamic>.from(jsonDecode(settingsStr)));
        if (_settings.voiceLocale.isNotEmpty) _localeId = _settings.voiceLocale;
      }
      _catalog = catStr != null
          ? (jsonDecode(catStr) as List).map((e) => KiranaItem.fromJson(Map<String, dynamic>.from(e))).toList()
          : defaultKiranaCatalog();
      if (histStr != null) {
        _history = (jsonDecode(histStr) as List).map((e) => SavedBill.fromJson(Map<String, dynamic>.from(e))).toList();
      }
      if (khataStr != null) {
        _customers = (jsonDecode(khataStr) as List).map((e) => CustomerKhata.fromJson(Map<String, dynamic>.from(e))).toList();
      }
    });
  }

  Future<void> _saveSettings() async =>
      (await SharedPreferences.getInstance()).setString(_kSettingsKey, jsonEncode(_settings.toJson()));

  Future<void> _saveCatalog() async =>
      (await SharedPreferences.getInstance()).setString(_kCatalogKey, jsonEncode(_catalog.map((e) => e.toJson()).toList()));

  Future<void> _saveHistory() async =>
      (await SharedPreferences.getInstance()).setString(_kHistoryKey, jsonEncode(_history.map((e) => e.toJson()).toList()));

  Future<void> _saveKhata() async =>
      (await SharedPreferences.getInstance()).setString(_kKhataKey, jsonEncode(_customers.map((e) => e.toJson()).toList()));

  // ==================== CONTINUOUS HANDS-FREE VOICE ENGINE ====================

  Future<void> _initSpeech() async {
    if (!(await Permission.microphone.request()).isGranted) {
      if (mounted) setState(() => _speechReady = false);
      return;
    }
    final available = await _speech.initialize(
      onStatus: (status) {
        if (!mounted) return;
        if (status == 'done' || status == 'notListening') {
          _commitActiveChunkAndMaybeRestart(
            restart: _settings.continuousVoice && !_userStoppedListening,
            delayMs: 80,
          );
        }
      },
      onError: (err) {
        if (!mounted) return;
        final msg = err.errorMsg.toLowerCase();
        if (msg.contains('language_not_supported') && _settings.useOnDeviceStt) {
          _stopListeningAndCommit();
          _showSnack('Offline pack missing for $_localeId. Turn OFF "Offline STT" or download language pack.', isError: true);
          return;
        }
        if (msg.contains('no_match') || msg.contains('speech_timeout') || msg.contains('client')) {
          _commitActiveChunkAndMaybeRestart(
            restart: _settings.continuousVoice && !_userStoppedListening,
            delayMs: 80,
          );
          return;
        }
        _consecutiveErrors++;
        if (_settings.continuousVoice && !_userStoppedListening && _consecutiveErrors < 4) {
          _commitActiveChunkAndMaybeRestart(restart: true, delayMs: 250);
        } else {
          _stopListeningAndCommit();
          _showSnack('Mic error: ${err.errorMsg}', isError: true);
        }
      },
    );

    if (available && _settings.voiceLocale.isEmpty) {
      try {
        final locales = await _speech.locales();
        final hi = locales.where((l) => l.localeId.toLowerCase().startsWith('hi')).toList();
        if (hi.isNotEmpty) {
          _localeId = hi.first.localeId;
        } else {
          final enIn = locales.where((l) => l.localeId.toLowerCase().contains('en_in') || l.localeId.toLowerCase().contains('en-in')).toList();
          if (enIn.isNotEmpty) _localeId = enIn.first.localeId;
        }
      } catch (_) {}
    }

    if (mounted) setState(() => _speechReady = available);
  }

  void _preserveDroppedOrResetItems(
    String prevRaw,
    String currRaw,
    List<BillLine> prevItems,
    List<BillLine> currItems,
  ) {
    if (prevItems.isEmpty || prevRaw.trim().isEmpty || currRaw.trim().isEmpty) {
      return;
    }
    final prevList = prevRaw.toLowerCase().split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    final currList = currRaw.toLowerCase().split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    if (prevList.isEmpty || currList.isEmpty) return;

    final prevSet = prevList.toSet();
    final currSet = currList.toSet();

    final overlapRatio = prevSet.intersection(currSet).length / prevSet.length;
    final prevNames = prevItems.map((e) => e.name).toSet();
    final currNames = currItems.map((e) => e.name).toSet();
    final sharedNames = prevNames.intersection(currNames);

    // Case 1: Android ne poora buffer reset karke bilkul naya phrase bhej diya
    if (currItems.isNotEmpty &&
        sharedNames.isEmpty &&
        (overlapRatio < 0.35 ||
            currList.length < prevList.length ||
            (_activeItemStableAt != null &&
                DateTime.now().difference(_activeItemStableAt!).inMilliseconds > 700))) {
      _currentBill.addAll(prevItems);
      _activeItemStableAt = null;
      return;
    }

    // Case 2: Android ne front item kaat diya (e.g. "2 kg sugar 1 kg dal" -> "1 kg dal")
    if (currList.length < prevList.length && prevNames.length > currNames.length) {
      final dropped = prevItems.where((p) => !currNames.contains(p.name)).toList();
      if (dropped.isNotEmpty) {
        _currentBill.addAll(dropped);
      }
    }
  }

  Future<void> _toggleListening() async {
    if (_isListening) {
      await _stopListeningAndCommit();
      return;
    }
    if (!_speechReady) {
      await _initSpeech();
      if (!_speechReady) {
        _showSnack('Microphone unavailable. Please grant mic permission.', isError: true);
        return;
      }
    }
    _userStoppedListening = false;
    _consecutiveErrors = 0;
    setState(() {
      _isListening = true;
      _liveTranscript = '';
      _lastRawWords = '';
      _lastIgnoredNoise = '';
      _activeItemStableAt = null;
      _activeUtteranceItems = [];
    });
    await _startListeningChunk();
  }

  Future<void> _startListeningChunk() async {
    if (!mounted || _userStoppedListening || !_isListening) return;
    _restartTimer?.cancel();
    if (_speech.isListening) {
      await _speech.stop();
      await Future.delayed(const Duration(milliseconds: 50));
    }
    if (!mounted || _userStoppedListening || !_isListening) return;

    final sessionId = ++_listenSessionId;
    _chunkActive = true;
    _lastRawWords = '';
    _activeItemStableAt = null;

    try {
      await _speech.listen(
        onResult: (result) {
          if (!mounted || sessionId != _listenSessionId) return;
          final words = result.recognizedWords.trim();
          if (words.isNotEmpty) _consecutiveErrors = 0;

          // Fix: Android partial results par confidence 0.0 ka matlab "score pending" hota hai
          final conf = result.hasConfidenceRating ? result.confidence : 1.0;
          if (!result.finalResult && conf > 0 && conf < 0.35 && _settings.ignoreNoise) {
            return;
          }

          if (words.isNotEmpty) {
            final res = KiranaVoiceParser.parse(
              words,
              _catalog,
              strictCatalogOnly: _settings.ignoreNoise,
            );
            setState(() {
              _preserveDroppedOrResetItems(
                _lastRawWords,
                words,
                _activeUtteranceItems,
                res.items,
              );
              _lastRawWords = words;
              _liveTranscript = words;
              _activeUtteranceItems = res.items;
              if (res.items.isNotEmpty && _activeItemStableAt == null) {
                _activeItemStableAt = DateTime.now();
              } else if (res.items.isEmpty) {
                _activeItemStableAt = null;
              }
              if (res.ignored.isNotEmpty) _lastIgnoredNoise = res.ignored.join(', ');
            });
          }

          if (result.finalResult) {
            _commitActiveChunkAndMaybeRestart(
              restart: _settings.continuousVoice && !_userStoppedListening,
              delayMs: 80,
            );
          }
        },
        onSoundLevelChange: (level) {
          if (!mounted || sessionId != _listenSessionId) return;
          final norm = ((level + 2.0) / 12.0).clamp(0.0, 1.0);
          setState(() => _soundLevel = norm);
        },
        listenOptions: SpeechListenOptions(
          localeId: _localeId,
          listenFor: const Duration(seconds: 60),
          pauseFor: const Duration(milliseconds: 1800),
          partialResults: true,
          cancelOnError: false,
          listenMode: ListenMode.dictation,
          onDevice: _settings.useOnDeviceStt,
        ),
      );
    } catch (_) {
      _commitActiveChunkAndMaybeRestart(
        restart: _settings.continuousVoice && !_userStoppedListening,
        delayMs: 250,
      );
    }
  }

  void _commitActiveChunkAndMaybeRestart({bool restart = true, int delayMs = 80}) {
    if (_chunkActive) {
      _chunkActive = false;
      setState(() {
        if (_activeUtteranceItems.isNotEmpty) {
          _currentBill.addAll(_activeUtteranceItems);
          _activeUtteranceItems = [];
        } else if (_liveTranscript.isNotEmpty && _settings.ignoreNoise) {
          _lastIgnoredNoise = _liveTranscript;
        }
        if (_liveTranscript.isNotEmpty) {
          _lastCommittedTranscript = _liveTranscript;
        }
        _liveTranscript = '';
        _lastRawWords = '';
        _activeItemStableAt = null;
        _soundLevel = 0.0;
      });
    }

    if (restart && !_userStoppedListening && _isListening && mounted) {
      if (_restartTimer?.isActive == true) return;
      _restartTimer = Timer(Duration(milliseconds: delayMs), () {
        if (mounted && _isListening && !_userStoppedListening) {
          _startListeningChunk();
        }
      });
    } else if (mounted && !restart) {
      _restartTimer?.cancel();
      setState(() {
        _isListening = false;
        _soundLevel = 0.0;
      });
    }
  }

  Future<void> _stopListeningAndCommit() async {
    _userStoppedListening = true;
    _restartTimer?.cancel();
    await _speech.stop();
    if (mounted) {
      setState(() {
        _isListening = false;
        _soundLevel = 0.0;
        if (_activeUtteranceItems.isNotEmpty) {
          _currentBill.addAll(_activeUtteranceItems);
          _activeUtteranceItems = [];
        }
        if (_liveTranscript.isNotEmpty) {
          _lastCommittedTranscript = _liveTranscript;
        }
        _liveTranscript = '';
        _lastRawWords = '';
        _activeItemStableAt = null;
        _chunkActive = false;
      });
    }
  }

  Future<void> _processManualText(String text, {bool allowAi = false}) async {
    final clean = text.trim();
    if (clean.isEmpty) return;

    List<BillLine> parsed = [];
    if (allowAi && _settings.useGeminiAi && _settings.geminiApiKey.trim().isNotEmpty) {
      setState(() => _isAiParsing = true);
      try {
        parsed = await GeminiVoiceService.parseOrder(
          spokenText: clean,
          catalog: _catalog,
          apiKey: _settings.geminiApiKey,
          model: _settings.geminiModel,
        );
      } catch (_) {
        _showSnack('AI unavailable, switched to offline parser.');
        parsed = KiranaVoiceParser.parse(clean, _catalog, strictCatalogOnly: false).items;
      } finally {
        if (mounted) setState(() => _isAiParsing = false);
      }
    } else {
      parsed = KiranaVoiceParser.parse(clean, _catalog, strictCatalogOnly: false).items;
    }

    if (parsed.isEmpty) {
      _showSnack('Could not recognize items. Try: 2 kg sugar, 50 ka tel');
      return;
    }
    setState(() => _currentBill.addAll(parsed));
  }

  // ==================== BILL CALCULATIONS ====================

  double get _subtotal => double.parse(_allDisplayedItems.fold(0.0, (sum, item) => sum + item.total).toStringAsFixed(2));

  double get _discountAmount {
    if (_discountValue <= 0) return 0.0;
    final raw = _discountIsPercent ? (_subtotal * _discountValue / 100.0) : _discountValue;
    return double.parse(raw.clamp(0.0, _subtotal).toStringAsFixed(2));
  }

  double get _roundOffAmount {
    if (!_enableRoundOff) return 0.0;
    final raw = _subtotal - _discountAmount;
    return double.parse((raw.roundToDouble() - raw).toStringAsFixed(2));
  }

  double get _grandTotal {
    final raw = _subtotal - _discountAmount;
    return _enableRoundOff ? raw.roundToDouble() : double.parse(raw.toStringAsFixed(2));
  }

  SavedBill _buildPreviewBill(String id, {String mode = 'Cash', CustomerKhata? customer}) => SavedBill(
        id: id,
        createdAt: DateTime.now(),
        items: _allDisplayedItems
            .map((e) => BillLine(name: e.name, qty: e.qty, unit: e.unit, rate: e.rate, isAmountBased: e.isAmountBased, fixedAmount: e.fixedAmount, isUnknown: e.isUnknown))
            .toList(),
        subtotal: _subtotal,
        discount: _discountAmount,
        roundOff: _roundOffAmount,
        total: _grandTotal,
        paymentMode: mode,
        customerId: customer?.id,
        customerName: customer?.name,
      );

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
        if (devices.isEmpty) _showSnack('No paired Bluetooth printers found. Pair in Phone Settings first.');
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
      _showSnack(ok ? 'Connected to ${device.name}' : 'Could not connect to printer.', isError: !ok);
    } catch (e) {
      _showSnack('Connection failed: $e', isError: true);
    }
  }

  Future<void> _printSavedBill(SavedBill bill) async {
    if (!await ThermalPrinterService.isConnected()) {
      _showSnack('Connect a Bluetooth printer in Settings first.', isError: true);
      return;
    }
    try {
      final ok = await ThermalPrinterService.printBill(bill, _settings);
      _showSnack(ok ? 'Bill sent to printer.' : 'Printing failed.', isError: !ok);
    } catch (e) {
      _showSnack('Print error: $e', isError: true);
    }
  }

  // ==================== DIALOGS: BILLING ====================

  void _showDiscountDialog() {
    final ctrl = TextEditingController(text: _discountValue > 0 ? fmtMoney(_discountValue) : '');
    bool isPct = _discountIsPercent;
    bool roundOff = _enableRoundOff;
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Discount & Round Off'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  ChoiceChip(label: const Text('Flat Rs.'), selected: !isPct, onSelected: (_) => setDialogState(() => isPct = false)),
                  const SizedBox(width: 8),
                  ChoiceChip(label: const Text('Percent %'), selected: isPct, onSelected: (_) => setDialogState(() => isPct = true)),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(labelText: isPct ? 'Discount (%)' : 'Discount (Rs.)', border: const OutlineInputBorder()),
              ),
              const SizedBox(height: 8),
              SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Auto Round Off Total'), value: roundOff, onChanged: (v) => setDialogState(() => roundOff = v)),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () {
                setState(() {
                  _discountValue = 0;
                  _discountIsPercent = false;
                  _enableRoundOff = true;
                });
                Navigator.pop(ctx);
              },
              child: const Text('Clear'),
            ),
            ElevatedButton(
              onPressed: () {
                setState(() {
                  _discountValue = double.tryParse(ctrl.text.trim()) ?? 0.0;
                  _discountIsPercent = isPct;
                  _enableRoundOff = roundOff;
                });
                Navigator.pop(ctx);
              },
              child: const Text('Apply'),
            ),
          ],
        ),
      ),
    );
  }

  void _showEditBillLineDialog(int index) {
    final item = _currentBill[index];
    final nameCtrl = TextEditingController(text: item.name);
    final qtyCtrl = TextEditingController(text: item.qty.toString());
    final rateCtrl = TextEditingController(text: (item.isAmountBased ? (item.fixedAmount ?? item.rate) : item.rate).toString());
    bool saveToCatalog = item.isUnknown && !item.isAmountBased;
    String selectedUnit = ['kg', 'litre', 'packet', 'piece'].contains(item.unit) ? item.unit : 'piece';

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Edit Bill Item'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Item Name')),
                if (!item.isAmountBased) ...[
                  TextField(controller: qtyCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: 'Quantity ($selectedUnit)')),
                  DropdownButtonFormField<String>(
                    key: ValueKey(selectedUnit),
                    initialValue: selectedUnit,
                    decoration: const InputDecoration(labelText: 'Unit'),
                    items: const [
                      DropdownMenuItem(value: 'kg', child: Text('kg')),
                      DropdownMenuItem(value: 'litre', child: Text('litre')),
                      DropdownMenuItem(value: 'packet', child: Text('packet')),
                      DropdownMenuItem(value: 'piece', child: Text('piece')),
                    ],
                    onChanged: (v) => setDialogState(() => selectedUnit = v ?? 'piece'),
                  ),
                ],
                TextField(
                  controller: rateCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(labelText: item.isAmountBased ? 'Total Amount (Rs.)' : 'Rate (Rs. per $selectedUnit)'),
                ),
                if (!item.isAmountBased)
                  CheckboxListTile(contentPadding: EdgeInsets.zero, title: const Text('Save to Master Rate List'), value: saveToCatalog, onChanged: (v) => setDialogState(() => saveToCatalog = v ?? false)),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () async {
                final newName = nameCtrl.text.trim();
                final newRate = double.tryParse(rateCtrl.text.trim()) ?? item.rate;
                if (newName.isEmpty) return;
                setState(() {
                  item.name = newName;
                  if (item.isAmountBased) {
                    item.fixedAmount = newRate;
                    item.rate = newRate;
                  } else {
                    item.qty = double.tryParse(qtyCtrl.text.trim()) ?? item.qty;
                    item.unit = selectedUnit;
                    item.rate = newRate;
                  }
                  item.isUnknown = false;
                  if (saveToCatalog && !item.isAmountBased && newRate > 0) {
                    final idx = _catalog.indexWhere((c) => c.name.toLowerCase() == newName.toLowerCase());
                    if (idx >= 0) {
                      _catalog[idx].rate = newRate;
                      _catalog[idx].unit = selectedUnit;
                    } else {
                      _catalog.insert(0, KiranaItem(id: DateTime.now().millisecondsSinceEpoch.toString(), name: newName, aliases: [newName.toLowerCase()], unit: selectedUnit, rate: newRate));
                    }
                  }
                });
                if (saveToCatalog && !item.isAmountBased && newRate > 0) await _saveCatalog();
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('Update'),
            ),
          ],
        ),
      ),
    );
  }

  void _showQuickPickCatalogSheet() {
    String query = '';
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final filtered = _catalog.where((item) {
            final q = query.toLowerCase();
            return item.name.toLowerCase().contains(q) || item.aliases.any((a) => a.toLowerCase().contains(q));
          }).toList();
          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.75,
            maxChildSize: 0.92,
            builder: (_, scrollCtrl) => Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: TextField(
                    autofocus: true,
                    decoration: const InputDecoration(hintText: 'Search item to add...', prefixIcon: Icon(Icons.search), border: OutlineInputBorder()),
                    onChanged: (v) => setSheetState(() => query = v),
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    controller: scrollCtrl,
                    itemCount: filtered.length,
                    itemBuilder: (_, i) {
                      final item = filtered[i];
                      return ListTile(
                        title: Text(item.name),
                        trailing: Text('Rs.${fmtMoney(item.rate)}/${item.unit}'),
                        onTap: () {
                          setState(() => _currentBill.add(BillLine(name: item.name, qty: 1, unit: item.unit, rate: item.rate)));
                          Navigator.pop(ctx);
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _showCheckoutDialog() async {
    if (_isListening) await _stopListeningAndCommit();
    if (!mounted || _currentBill.isEmpty) return;

    String paymentMode = 'Cash';
    CustomerKhata? selectedCustomer = _customers.isNotEmpty ? _customers.first : null;
    final newCustNameCtrl = TextEditingController();
    final newCustPhoneCtrl = TextEditingController();
    bool printAfterSave = _printerConnected;
    bool shareAfterSave = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text('Checkout • Rs.${fmtMoney(_grandTotal)}'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Payment Mode', style: TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: ['Cash', 'UPI', 'Credit']
                      .map((mode) => ChoiceChip(
                            label: Text(mode == 'Credit' ? 'Credit (Khata)' : mode),
                            selected: paymentMode == mode,
                            onSelected: (_) => setDialogState(() => paymentMode = mode),
                          ))
                      .toList(),
                ),
                if (paymentMode == 'Credit') ...[
                  const SizedBox(height: 12),
                  if (_customers.isNotEmpty)
                    DropdownButtonFormField<CustomerKhata>(
                      key: ValueKey(selectedCustomer?.id),
                      initialValue: selectedCustomer,
                      decoration: const InputDecoration(labelText: 'Select Customer', border: OutlineInputBorder()),
                      items: _customers.map((c) => DropdownMenuItem(value: c, child: Text('${c.name} (Due: Rs.${fmtMoney(c.balance)})'))).toList(),
                      onChanged: (v) => setDialogState(() => selectedCustomer = v),
                    ),
                  const SizedBox(height: 10),
                  const Text('Or add new customer:', style: TextStyle(fontSize: 12, color: Colors.grey)),
                  const SizedBox(height: 6),
                  TextField(controller: newCustNameCtrl, decoration: const InputDecoration(labelText: 'New Customer Name', border: OutlineInputBorder(), isDense: true)),
                  const SizedBox(height: 8),
                  TextField(controller: newCustPhoneCtrl, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'Mobile Number (optional)', border: OutlineInputBorder(), isDense: true)),
                ],
                const Divider(height: 24),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Print thermal receipt'),
                  subtitle: Text(_printerConnected ? 'Printer connected' : 'No printer connected'),
                  value: printAfterSave,
                  onChanged: _printerConnected ? (v) => setDialogState(() => printAfterSave = v ?? false) : null,
                ),
                CheckboxListTile(contentPadding: EdgeInsets.zero, title: const Text('Share on WhatsApp'), value: shareAfterSave, onChanged: (v) => setDialogState(() => shareAfterSave = v ?? false)),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.green.shade700, foregroundColor: Colors.white),
              onPressed: () async {
                CustomerKhata? billCustomer;
                if (paymentMode == 'Credit') {
                  final newName = newCustNameCtrl.text.trim();
                  if (newName.isNotEmpty) {
                    billCustomer = CustomerKhata(id: DateTime.now().millisecondsSinceEpoch.toString(), name: newName, phone: newCustPhoneCtrl.text.trim(), entries: []);
                    _customers.insert(0, billCustomer);
                  } else if (selectedCustomer != null) {
                    billCustomer = selectedCustomer;
                  } else {
                    _showSnack('Select or enter a customer name for Khata.', isError: true);
                    return;
                  }
                }
                final billNo = 'BILL-${_history.length + 101}';
                final savedBill = _buildPreviewBill(billNo, mode: paymentMode, customer: billCustomer);
                setState(() {
                  _history.insert(0, savedBill);
                  if (paymentMode == 'Credit' && billCustomer != null) {
                    billCustomer.entries.insert(0, KhataEntry(id: DateTime.now().microsecondsSinceEpoch.toString(), date: savedBill.createdAt, type: 'debit', amount: savedBill.total, note: 'Bill $billNo (${savedBill.items.length} items)'));
                  }
                  _currentBill.clear();
                  _lastCommittedTranscript = '';
                  _lastIgnoredNoise = '';
                  _lastRawWords = '';
                  _activeItemStableAt = null;
                  _discountValue = 0;
                  _discountIsPercent = false;
                });
                await _saveHistory();
                if (paymentMode == 'Credit') await _saveKhata();
                if (ctx.mounted) Navigator.pop(ctx);
                _showSnack('$billNo saved ($paymentMode).');
                if (printAfterSave) await _printSavedBill(savedBill);
                if (shareAfterSave) await WhatsAppHelper.shareBill(bill: savedBill, settings: _settings, phone: billCustomer?.phone);
              },
              child: const Text('Save Bill'),
            ),
          ],
        ),
      ),
    );
  }

  // ==================== DIALOGS: RATE LIST & CSV ====================

  void _showAddOrEditCatalogDialog({KiranaItem? existing}) {
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final aliasCtrl = TextEditingController(text: existing?.aliases.join(', ') ?? '');
    final rateCtrl = TextEditingController(text: existing != null ? fmtMoney(existing.rate) : '');
    String selectedUnit = existing?.unit ?? 'kg';

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(existing == null ? 'Add New Item' : 'Edit Item'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Display Name (e.g. Sugar)')),
                TextField(controller: aliasCtrl, decoration: const InputDecoration(labelText: 'Voice Aliases (comma separated)', hintText: 'sugar, cheeni, shakkar')),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  key: ValueKey(selectedUnit),
                  initialValue: selectedUnit,
                  decoration: const InputDecoration(labelText: 'Unit'),
                  items: const [
                    DropdownMenuItem(value: 'kg', child: Text('kg')),
                    DropdownMenuItem(value: 'litre', child: Text('litre')),
                    DropdownMenuItem(value: 'packet', child: Text('packet')),
                    DropdownMenuItem(value: 'piece', child: Text('piece')),
                  ],
                  onChanged: (v) => setDialogState(() => selectedUnit = v ?? 'kg'),
                ),
                TextField(controller: rateCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Rate (Rs.)')),
              ],
            ),
          ),
          actions: [
            if (existing != null)
              TextButton(
                onPressed: () async {
                  setState(() => _catalog.remove(existing));
                  await _saveCatalog();
                  if (ctx.mounted) Navigator.pop(ctx);
                },
                child: const Text('Delete', style: TextStyle(color: Colors.red)),
              ),
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () async {
                final name = nameCtrl.text.trim();
                final rate = double.tryParse(rateCtrl.text.trim()) ?? 0.0;
                if (name.isEmpty || rate <= 0) {
                  _showSnack('Enter a valid name and rate.', isError: true);
                  return;
                }
                final aliases = aliasCtrl.text.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
                setState(() {
                  if (existing == null) {
                    _catalog.insert(0, KiranaItem(id: DateTime.now().millisecondsSinceEpoch.toString(), name: name, aliases: aliases.isEmpty ? [name.toLowerCase()] : aliases, unit: selectedUnit, rate: rate));
                  } else {
                    existing.name = name;
                    existing.aliases = aliases.isEmpty ? [name.toLowerCase()] : aliases;
                    existing.unit = selectedUnit;
                    existing.rate = rate;
                  }
                });
                await _saveCatalog();
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }

  void _showCsvImportDialog() {
    final pasteCtrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Import Rate List (CSV)'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Excel Format:\nName,Aliases,Unit,Rate\nSugar,cheeni|shakkar,kg,44', style: TextStyle(fontSize: 12, fontFamily: 'monospace')),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.upload_file),
                  label: const Text('Pick .csv File'),
                  onPressed: () async {
                    try {
                      final result = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['csv', 'txt'], withData: true);
                      if (result == null || result.files.isEmpty) return;
                      final Uint8List? bytes = result.files.single.bytes;
                      if (bytes == null) {
                        _showSnack('Could not read file. Please paste CSV below.', isError: true);
                        return;
                      }
                      final stats = CsvCatalogHelper.mergeCsvIntoCatalog(utf8.decode(bytes), _catalog);
                      setState(() {});
                      await _saveCatalog();
                      if (ctx.mounted) Navigator.pop(ctx);
                      _showSnack('Imported: ${stats.added} added, ${stats.updated} updated, ${stats.skipped} skipped.');
                    } catch (e) {
                      _showSnack('CSV import failed: $e', isError: true);
                    }
                  },
                ),
              ),
              const SizedBox(height: 12),
              const Text('Or paste CSV text directly:', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              TextField(controller: pasteCtrl, maxLines: 5, decoration: const InputDecoration(hintText: 'Name,Aliases,Unit,Rate\nGhee,desi ghee,kg,620', border: OutlineInputBorder())),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () async {
              final text = pasteCtrl.text.trim();
              if (text.isEmpty) return;
              final stats = CsvCatalogHelper.mergeCsvIntoCatalog(text, _catalog);
              setState(() {});
              await _saveCatalog();
              if (ctx.mounted) Navigator.pop(ctx);
              _showSnack('Imported: ${stats.added} added, ${stats.updated} updated, ${stats.skipped} skipped.');
            },
            child: const Text('Import Text'),
          ),
        ],
      ),
    );
  }

  void _showCsvExportDialog() {
    final csv = CsvCatalogHelper.exportToCsv(_catalog);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Export Rate List (CSV)'),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Copy and save as rate_list.csv to open in Excel or Google Sheets:', style: TextStyle(fontSize: 12)),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(color: Colors.grey.shade100, border: Border.all(color: Colors.grey.shade300), borderRadius: BorderRadius.circular(8)),
                  child: SelectableText(csv, style: const TextStyle(fontSize: 11, fontFamily: 'monospace')),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
          ElevatedButton.icon(
            icon: const Icon(Icons.copy),
            label: const Text('Copy CSV'),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: csv));
              if (ctx.mounted) Navigator.pop(ctx);
              _showSnack('CSV copied to clipboard.');
            },
          ),
        ],
      ),
    );
  }

  // ==================== DIALOGS: KHATA ====================

  void _showAddCustomerDialog() {
    final nameCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();
    final openingCtrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add Khata Customer'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Customer Name')),
            TextField(controller: phoneCtrl, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'Mobile Number')),
            TextField(controller: openingCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Opening Balance Due (Rs., optional)')),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () async {
              final name = nameCtrl.text.trim();
              if (name.isEmpty) return;
              final opening = double.tryParse(openingCtrl.text.trim()) ?? 0.0;
              setState(() => _customers.insert(0, CustomerKhata(
                    id: DateTime.now().millisecondsSinceEpoch.toString(),
                    name: name,
                    phone: phoneCtrl.text.trim(),
                    entries: opening > 0
                        ? [KhataEntry(id: DateTime.now().microsecondsSinceEpoch.toString(), date: DateTime.now(), type: 'debit', amount: opening, note: 'Opening Balance')]
                        : [],
                  )));
              await _saveKhata();
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  void _showCustomerLedgerSheet(CustomerKhata customer) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          void addEntry(String type) {
            final amtCtrl = TextEditingController();
            final noteCtrl = TextEditingController(text: type == 'credit' ? 'Payment Received' : 'Manual Credit');
            showDialog(
              context: ctx,
              builder: (dCtx) => AlertDialog(
                title: Text(type == 'credit' ? 'Receive Payment' : 'Add Credit'),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(controller: amtCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Amount (Rs.)')),
                    TextField(controller: noteCtrl, decoration: const InputDecoration(labelText: 'Note')),
                  ],
                ),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(dCtx), child: const Text('Cancel')),
                  ElevatedButton(
                    onPressed: () async {
                      final amt = double.tryParse(amtCtrl.text.trim()) ?? 0.0;
                      if (amt <= 0) return;
                      setState(() => customer.entries.insert(0, KhataEntry(id: DateTime.now().microsecondsSinceEpoch.toString(), date: DateTime.now(), type: type, amount: amt, note: noteCtrl.text.trim())));
                      setSheetState(() {});
                      await _saveKhata();
                      if (dCtx.mounted) Navigator.pop(dCtx);
                    },
                    child: const Text('Save'),
                  ),
                ],
              ),
            );
          }

          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.78,
            maxChildSize: 0.95,
            builder: (_, scrollCtrl) => Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(customer.name, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                            if (customer.phone.isNotEmpty) Text(customer.phone, style: const TextStyle(color: Colors.grey)),
                          ],
                        ),
                      ),
                      Text('Due: Rs.${fmtMoney(customer.balance)}', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: customer.balance > 0 ? Colors.red.shade700 : Colors.green.shade700)),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(backgroundColor: Colors.green.shade700, foregroundColor: Colors.white),
                          icon: const Icon(Icons.payment),
                          label: const Text('Got Payment'),
                          onPressed: () => addEntry('credit'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(child: OutlinedButton.icon(icon: const Icon(Icons.add), label: const Text('Add Due'), onPressed: () => addEntry('debit'))),
                      const SizedBox(width: 8),
                      IconButton.filledTonal(
                        tooltip: 'WhatsApp Reminder',
                        icon: const Icon(Icons.send, color: Colors.green),
                        onPressed: customer.balance <= 0
                            ? null
                            : () async {
                                if (!await WhatsAppHelper.sendKhataReminder(customer: customer, settings: _settings)) {
                                  _showSnack('Could not open WhatsApp.', isError: true);
                                }
                              },
                      ),
                    ],
                  ),
                  const Divider(height: 20),
                  Expanded(
                    child: customer.entries.isEmpty
                        ? const Center(child: Text('No transactions recorded yet.', style: TextStyle(color: Colors.grey)))
                        : ListView.separated(
                            controller: scrollCtrl,
                            itemCount: customer.entries.length,
                            separatorBuilder: (_, __) => const Divider(height: 1),
                            itemBuilder: (_, i) {
                              final e = customer.entries[i];
                              final isCredit = e.type == 'credit';
                              return ListTile(
                                dense: true,
                                leading: Icon(isCredit ? Icons.arrow_downward : Icons.arrow_upward, color: isCredit ? Colors.green : Colors.red),
                                title: Text(e.note),
                                subtitle: Text(fmtDateTime(e.date)),
                                trailing: Text('${isCredit ? "-" : "+"} Rs.${fmtMoney(e.amount)}', style: TextStyle(fontWeight: FontWeight.bold, color: isCredit ? Colors.green : Colors.red)),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  // ==================== BUILD UI ====================

  @override
  Widget build(BuildContext context) {
    final isHindi = _localeId.toLowerCase().startsWith('hi');
    return Scaffold(
      appBar: AppBar(
        title: Text(
          const ['Voice Billing', 'Master Rate List', 'Customer Khata', 'Bill History', 'Settings'][_tabIndex],
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        actions: [
          if (_tabIndex == 0) ...[
            TextButton(
              onPressed: () async {
                setState(() {
                  _localeId = isHindi ? 'en_IN' : 'hi_IN';
                  _settings.voiceLocale = _localeId;
                });
                await _saveSettings();
                _showSnack(isHindi ? 'Mic language: English/Hinglish' : 'Mic language: Hindi (hi_IN)');
                if (_isListening) {
                  await _stopListeningAndCommit();
                  await _toggleListening();
                }
              },
              child: Text(isHindi ? 'HI' : 'EN', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            ),
            IconButton(
              tooltip: 'Clear Bill',
              icon: const Icon(Icons.clear_all),
              onPressed: _allDisplayedItems.isEmpty && _lastCommittedTranscript.isEmpty && _lastIgnoredNoise.isEmpty
                  ? null
                  : () async {
                      if (_isListening) await _stopListeningAndCommit();
                      setState(() {
                        _currentBill.clear();
                        _activeUtteranceItems.clear();
                        _discountValue = 0;
                        _lastCommittedTranscript = '';
                        _lastIgnoredNoise = '';
                        _lastRawWords = '';
                        _activeItemStableAt = null;
                      });
                    },
            ),
          ],
          if (_tabIndex == 1) ...[
            IconButton(tooltip: 'Import CSV', icon: const Icon(Icons.upload_file), onPressed: _showCsvImportDialog),
            IconButton(tooltip: 'Export CSV', icon: const Icon(Icons.download), onPressed: _showCsvExportDialog),
          ],
        ],
      ),
      body: IndexedStack(
        index: _tabIndex,
        children: [_buildBillingTab(), _buildRateListTab(), _buildKhataTab(), _buildHistoryTab(), _buildSettingsTab()],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex,
        onDestinationSelected: (i) => setState(() => _tabIndex = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.mic), label: 'Billing'),
          NavigationDestination(icon: Icon(Icons.list_alt), label: 'Rates'),
          NavigationDestination(icon: Icon(Icons.account_balance_wallet), label: 'Khata'),
          NavigationDestination(icon: Icon(Icons.history), label: 'History'),
          NavigationDestination(icon: Icon(Icons.settings), label: 'Settings'),
        ],
      ),
    );
  }

  Widget _buildBillingTab() {
    final totalItems = _allDisplayedItems;
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.all(10),
          color: Colors.green.shade50,
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _manualInputCtrl,
                      decoration: InputDecoration(
                        hintText: 'Type: 2 kg sugar, 50 ka haldi...',
                        filled: true,
                        fillColor: Colors.white,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      onSubmitted: (val) {
                        if (val.trim().isNotEmpty) {
                          _processManualText(val, allowAi: true);
                          _manualInputCtrl.clear();
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 6),
                  IconButton.filled(
                    tooltip: 'Add Item',
                    style: IconButton.styleFrom(backgroundColor: Colors.green.shade700),
                    icon: _isAiParsing
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : const Icon(Icons.add),
                    onPressed: _isAiParsing
                        ? null
                        : () {
                            if (_manualInputCtrl.text.trim().isNotEmpty) {
                              _processManualText(_manualInputCtrl.text, allowAi: true);
                              _manualInputCtrl.clear();
                            }
                          },
                  ),
                  IconButton.outlined(tooltip: 'Pick from Rate List', icon: const Icon(Icons.search), onPressed: _showQuickPickCatalogSheet),
                ],
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: ElevatedButton.icon(
                  onPressed: _toggleListening,
                  icon: Icon(_isListening ? Icons.stop_circle : Icons.mic, size: 26),
                  label: Text(
                    _isListening
                        ? (_settings.continuousVoice ? 'Non-Stop Listening • Tap to Stop' : 'Listening • Tap to Stop')
                        : (_settings.continuousVoice ? 'Start Non-Stop Billing' : 'Tap to Speak Items'),
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _isListening ? Colors.red.shade600 : Colors.green.shade700,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                ),
              ),
              if (_isListening)
                Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: _soundLevel,
                      minHeight: 4,
                      backgroundColor: Colors.green.shade100,
                      color: Colors.red.shade400,
                    ),
                  ),
                ),
              const SizedBox(height: 6),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    FilterChip(
                      label: const Text('Non-Stop', style: TextStyle(fontSize: 12)),
                      selected: _settings.continuousVoice,
                      onSelected: (v) async {
                        setState(() => _settings.continuousVoice = v);
                        await _saveSettings();
                      },
                    ),
                    const SizedBox(width: 6),
                    FilterChip(
                      label: const Text('Ignore Noise', style: TextStyle(fontSize: 12)),
                      selected: _settings.ignoreNoise,
                      onSelected: (v) async {
                        setState(() => _settings.ignoreNoise = v);
                        await _saveSettings();
                      },
                    ),
                    const SizedBox(width: 6),
                    FilterChip(
                      label: const Text('Offline STT', style: TextStyle(fontSize: 12)),
                      selected: _settings.useOnDeviceStt,
                      onSelected: (v) async {
                        setState(() => _settings.useOnDeviceStt = v);
                        await _saveSettings();
                      },
                    ),
                  ],
                ),
              ),
              if (_liveTranscript.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('Listening: "$_liveTranscript"', style: TextStyle(color: Colors.green.shade900, fontStyle: FontStyle.italic, fontSize: 13)),
                )
              else if (_lastCommittedTranscript.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('Last heard: "$_lastCommittedTranscript"', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: Colors.blueGrey.shade700, fontSize: 12)),
                ),
              if (_lastIgnoredNoise.isNotEmpty && _settings.ignoreNoise)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text('Ignored noise: $_lastIgnoredNoise', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: Colors.grey.shade600, fontSize: 11)),
                ),
            ],
          ),
        ),
        Expanded(
          child: totalItems.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text(
                          'Start Non-Stop Billing dabakar bina ruke bolein:\n"2 kilo chini, aadha kilo dal, 50 ka haldi, 2 maggi"\n(Items bolte hi step-by-step live judenge)',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.grey, fontSize: 14),
                        ),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 6,
                          alignment: WrapAlignment.center,
                          children: [
                            ActionChip(
                              label: const Text('Test: 2 kilo chini, dhai sau gram jeera'),
                              onPressed: () => _processManualText('2 kilo chini dhai sau gram jeera'),
                            ),
                            ActionChip(
                              label: const Text('Test: haldi 50 ka, 2 maggi'),
                              onPressed: () => _processManualText('haldi 50 ka 2 maggi'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                )
              : ListView.separated(
                  itemCount: totalItems.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (_, i) {
                    final isLive = i >= _currentBill.length;
                    final item = totalItems[i];
                    return ListTile(
                      tileColor: isLive
                          ? Colors.green.shade50
                          : (item.isUnknown ? Colors.orange.shade50 : null),
                      onTap: isLive ? null : () => _showEditBillLineDialog(i),
                      title: Row(
                        children: [
                          if (item.isUnknown) const Padding(padding: EdgeInsets.only(right: 4), child: Icon(Icons.warning_amber, size: 18, color: Colors.deepOrange)),
                          Expanded(child: Text(item.name, style: const TextStyle(fontWeight: FontWeight.bold))),
                          if (isLive)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(color: Colors.green.shade700, borderRadius: BorderRadius.circular(10)),
                              child: const Text('LIVE', style: TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold)),
                            ),
                        ],
                      ),
                      subtitle: Text(
                        item.isUnknown
                            ? '${item.qtyDisplay} • Not in Rate List (tap to set rate)'
                            : item.isAmountBased ? item.qtyDisplay : '${item.qtyDisplay} x Rs.${fmtMoney(item.rate)}',
                        style: TextStyle(color: item.isUnknown ? Colors.deepOrange : Colors.grey.shade700),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text('Rs.${fmtMoney(item.total)}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                          if (!isLive)
                            IconButton(icon: const Icon(Icons.delete_outline, color: Colors.red), onPressed: () => setState(() => _currentBill.removeAt(i))),
                        ],
                      ),
                    );
                  },
                ),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
          decoration: BoxDecoration(color: Colors.white, boxShadow: [BoxShadow(color: Colors.grey.shade300, blurRadius: 6, offset: const Offset(0, -2))]),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  TextButton.icon(onPressed: totalItems.isEmpty ? null : _showDiscountDialog, icon: const Icon(Icons.edit, size: 16), label: Text(_discountAmount > 0 ? 'Disc: -Rs.${fmtMoney(_discountAmount)}' : 'Discount / Round')),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text('${totalItems.length} items${_roundOffAmount != 0 ? " • R/O ${_roundOffAmount > 0 ? "+" : ""}${_roundOffAmount.toStringAsFixed(2)}" : ""}', style: const TextStyle(fontSize: 11, color: Colors.grey)),
                      Text('Total: Rs.${fmtMoney(_grandTotal)}', style: TextStyle(fontSize: 21, fontWeight: FontWeight.bold, color: Colors.green.shade800)),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: totalItems.isEmpty
                          ? null
                          : () async {
                              if (_isListening) await _stopListeningAndCommit();
                              await WhatsAppHelper.shareBill(bill: _buildPreviewBill('DRAFT'), settings: _settings);
                            },
                      icon: const Icon(Icons.share, size: 18),
                      label: const Text('WhatsApp'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: totalItems.isEmpty
                          ? null
                          : () async {
                              if (_isListening) await _stopListeningAndCommit();
                              await _printSavedBill(_buildPreviewBill('DRAFT'));
                            },
                      icon: const Icon(Icons.print, size: 18),
                      label: const Text('Print'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: ElevatedButton.icon(onPressed: totalItems.isEmpty ? null : _showCheckoutDialog, icon: const Icon(Icons.check_circle, size: 18), label: const Text('Checkout'), style: ElevatedButton.styleFrom(backgroundColor: Colors.green.shade700, foregroundColor: Colors.white))),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildRateListTab() {
    final query = _rateSearchCtrl.text.trim().toLowerCase();
    final filtered = _catalog.where((item) => query.isEmpty || item.name.toLowerCase().contains(query) || item.aliases.any((a) => a.toLowerCase().contains(query))).toList();
    return Scaffold(
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(10),
            child: TextField(
              controller: _rateSearchCtrl,
              decoration: InputDecoration(
                hintText: 'Search rate list (${_catalog.length} items)...',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: query.isNotEmpty ? IconButton(icon: const Icon(Icons.clear), onPressed: () {
                  _rateSearchCtrl.clear();
                  setState(() {});
                }) : null,
                border: const OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
          Expanded(
            child: ListView.separated(
              itemCount: filtered.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (_, i) {
                final item = filtered[i];
                return ListTile(
                  title: Text(item.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text('Aliases: ${item.aliases.take(5).join(", ")}', maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: Text('Rs.${fmtMoney(item.rate)} / ${item.unit}', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: Colors.green.shade800)),
                  onTap: () => _showAddOrEditCatalogDialog(existing: item),
                );
              },
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(onPressed: () => _showAddOrEditCatalogDialog(), icon: const Icon(Icons.add), label: const Text('Add Item'), backgroundColor: Colors.green.shade700, foregroundColor: Colors.white),
    );
  }

  Widget _buildKhataTab() {
    final totalDue = _customers.fold<double>(0.0, (sum, c) => sum + (c.balance > 0 ? c.balance : 0.0));
    return Scaffold(
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            color: Colors.red.shade50,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('${_customers.length} Customers', style: const TextStyle(fontWeight: FontWeight.w600)),
                Text('Total Receivable: Rs.${fmtMoney(totalDue)}', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.red.shade800)),
              ],
            ),
          ),
          Expanded(
            child: _customers.isEmpty
                ? const Center(child: Text('No Khata customers yet.\nTap "Add Customer" or checkout a bill on Credit.', textAlign: TextAlign.center, style: TextStyle(color: Colors.grey)))
                : ListView.separated(
                    itemCount: _customers.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (_, i) {
                      final cust = _customers[i];
                      return ListTile(
                        leading: CircleAvatar(backgroundColor: Colors.green.shade100, child: Text(cust.name[0].toUpperCase())),
                        title: Text(cust.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                        subtitle: Text(cust.phone.isNotEmpty ? cust.phone : 'No phone saved'),
                        trailing: Text('Rs.${fmtMoney(cust.balance)}', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: cust.balance > 0 ? Colors.red.shade700 : Colors.green.shade700)),
                        onTap: () => _showCustomerLedgerSheet(cust),
                      );
                    },
                  ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(onPressed: _showAddCustomerDialog, icon: const Icon(Icons.person_add), label: const Text('Add Customer'), backgroundColor: Colors.green.shade700, foregroundColor: Colors.white),
    );
  }

  Widget _buildHistoryTab() {
    final now = DateTime.now();
    final todayBills = _history.where((b) => isSameDay(b.createdAt, now));
    double todaySales = 0, todayCash = 0, todayUpi = 0, todayCredit = 0;
    for (final b in todayBills) {
      todaySales += b.total;
      if (b.paymentMode == 'Cash') {
        todayCash += b.total;
      } else if (b.paymentMode == 'UPI') {
        todayUpi += b.total;
      } else {
        todayCredit += b.total;
      }
    }
    final q = _historySearchCtrl.text.trim().toLowerCase();
    final filtered = _history.where((b) => q.isEmpty || b.id.toLowerCase().contains(q) || (b.customerName?.toLowerCase().contains(q) ?? false) || b.paymentMode.toLowerCase().contains(q)).toList();

    return Column(
      children: [
        Container(
          width: double.infinity,
          margin: const EdgeInsets.all(10),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: Colors.green.shade50, borderRadius: BorderRadius.circular(10), border: Border.all(color: Colors.green.shade200)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text("Today's Summary (${todayBills.length} bills)", style: const TextStyle(fontWeight: FontWeight.bold)),
                  Text('Rs.${fmtMoney(todaySales)}', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.green.shade800)),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(spacing: 12, runSpacing: 4, children: [
                Text('Cash: Rs.${fmtMoney(todayCash)}', style: const TextStyle(fontSize: 12)),
                Text('UPI: Rs.${fmtMoney(todayUpi)}', style: const TextStyle(fontSize: 12)),
                Text('Credit: Rs.${fmtMoney(todayCredit)}', style: const TextStyle(fontSize: 12)),
              ]),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: TextField(
            controller: _historySearchCtrl,
            decoration: InputDecoration(
              hintText: 'Search bill no, customer, mode...',
              prefixIcon: const Icon(Icons.search),
              isDense: true,
              border: const OutlineInputBorder(),
              suffixIcon: q.isNotEmpty ? IconButton(icon: const Icon(Icons.clear), onPressed: () {
                _historySearchCtrl.clear();
                setState(() {});
              }) : null,
            ),
            onChanged: (_) => setState(() {}),
          ),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: filtered.isEmpty
              ? const Center(child: Text('No bills found.', style: TextStyle(color: Colors.grey)))
              : ListView.builder(
                  itemCount: filtered.length,
                  itemBuilder: (_, i) {
                    final bill = filtered[i];
                    return Card(
                      margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      child: ExpansionTile(
                        title: Text('${bill.id} • Rs.${fmtMoney(bill.total)}', style: const TextStyle(fontWeight: FontWeight.bold)),
                        subtitle: Text('${fmtDateTime(bill.createdAt)} • ${bill.paymentMode}${bill.customerName != null ? " (${bill.customerName})" : ""}'),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(tooltip: 'Reprint', icon: const Icon(Icons.print), onPressed: () => _printSavedBill(bill)),
                            IconButton(tooltip: 'Share WhatsApp', icon: const Icon(Icons.share, color: Colors.green), onPressed: () => WhatsAppHelper.shareBill(bill: bill, settings: _settings)),
                          ],
                        ),
                        children: bill.items.map((item) => ListTile(dense: true, title: Text(item.name), subtitle: Text(item.qtyDisplay), trailing: Text('Rs.${fmtMoney(item.total)}'))).toList(),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildSettingsTab() {
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(children: [Icon(Icons.store, color: Colors.green), SizedBox(width: 8), Text('Shop Details (For Receipts)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold))]),
                const SizedBox(height: 8),
                Text('Name: ${_settings.shopName}'),
                Text('Address: ${_settings.shopAddress}'),
                if (_settings.shopPhone.isNotEmpty) Text('Phone: ${_settings.shopPhone}'),
                const SizedBox(height: 8),
                OutlinedButton.icon(icon: const Icon(Icons.edit), label: const Text('Edit Shop Details'), onPressed: _showShopDetailsDialog),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(_printerConnected ? Icons.bluetooth_connected : Icons.bluetooth, color: _printerConnected ? Colors.green : Colors.grey),
                    const SizedBox(width: 8),
                    const Expanded(child: Text('Bluetooth Thermal Printer', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold))),
                    if (_printerConnected)
                      TextButton(
                        onPressed: () async {
                          await ThermalPrinterService.disconnect();
                          setState(() {
                            _printerConnected = false;
                            _connectedPrinterName = '';
                          });
                        },
                        child: const Text('Disconnect'),
                      ),
                  ],
                ),
                Text(_printerConnected ? 'Status: Connected (${_connectedPrinterName.isNotEmpty ? _connectedPrinterName : "Printer"})' : 'Status: Not connected', style: TextStyle(color: _printerConnected ? Colors.green : Colors.grey)),
                const SizedBox(height: 10),
                Row(
                  children: [
                    const Text('Paper Size: '),
                    const SizedBox(width: 8),
                    ChoiceChip(label: const Text('58mm'), selected: _settings.paperWidth == 58, onSelected: (_) async {
                      setState(() => _settings.paperWidth = 58);
                      await _saveSettings();
                    }),
                    const SizedBox(width: 8),
                    ChoiceChip(label: const Text('80mm'), selected: _settings.paperWidth == 80, onSelected: (_) async {
                      setState(() => _settings.paperWidth = 80);
                      await _saveSettings();
                    }),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        icon: _scanningPrinters ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.refresh),
                        label: const Text('Load Paired'),
                        onPressed: _scanningPrinters ? null : _loadPairedPrinters,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ElevatedButton.icon(
                        icon: const Icon(Icons.receipt_long),
                        label: const Text('Test Print'),
                        onPressed: _printerConnected
                            ? () async {
                                final ok = await ThermalPrinterService.printTestReceipt(_settings);
                                _showSnack(ok ? 'Test receipt printed.' : 'Print failed.', isError: !ok);
                              }
                            : null,
                      ),
                    ),
                  ],
                ),
                if (_pairedPrinters.isNotEmpty) ...[
                  const Divider(height: 18),
                  ..._pairedPrinters.map((d) => ListTile(dense: true, leading: const Icon(Icons.print), title: Text(d.name), subtitle: Text(d.macAdress), trailing: ElevatedButton(onPressed: () => _connectPrinter(d), child: const Text('Connect')))),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(children: [Icon(Icons.auto_awesome, color: Colors.deepPurple), SizedBox(width: 8), Text('Gemini AI (Manual Input)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold))]),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Use Gemini AI for typed orders'),
                  subtitle: const Text('Voice runs instant offline for speed; AI helps with typed text.'),
                  value: _settings.useGeminiAi,
                  onChanged: (v) async {
                    setState(() => _settings.useGeminiAi = v);
                    await _saveSettings();
                  },
                ),
                Text('API Key: ${_settings.geminiApiKey.trim().isEmpty ? "Not set" : "Saved (${_settings.geminiApiKey.length} chars)"}', style: const TextStyle(fontSize: 13)),
                Text('Model: ${_settings.geminiModel}', style: const TextStyle(fontSize: 13, color: Colors.grey)),
                const SizedBox(height: 8),
                OutlinedButton.icon(icon: const Icon(Icons.edit), label: const Text('Configure API Key & Model'), onPressed: _showGeminiSettingsDialog),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: ListTile(
            leading: const Icon(Icons.restore, color: Colors.red),
            title: const Text('Reset Default Rate List'),
            subtitle: const Text('Restores 20 starter items with Hindi/Hinglish aliases'),
            onTap: () => showDialog(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const Text('Reset Rate List?'),
                content: const Text('This replaces your current rate list with the 20 default items (including improved Hindi/STT aliases). Bill history and Khata stay safe.'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
                    onPressed: () async {
                      setState(() => _catalog = defaultKiranaCatalog());
                      await _saveCatalog();
                      if (ctx.mounted) Navigator.pop(ctx);
                      _showSnack('Default rate list restored.');
                    },
                    child: const Text('Reset'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  void _showShopDetailsDialog() {
    final nameCtrl = TextEditingController(text: _settings.shopName);
    final addrCtrl = TextEditingController(text: _settings.shopAddress);
    final phoneCtrl = TextEditingController(text: _settings.shopPhone);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Edit Shop Details'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Shop Name')),
            TextField(controller: addrCtrl, decoration: const InputDecoration(labelText: 'Shop Address')),
            TextField(controller: phoneCtrl, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'Phone Number')),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () async {
              setState(() {
                _settings.shopName = nameCtrl.text.trim().isEmpty ? 'My Kirana Store' : nameCtrl.text.trim();
                _settings.shopAddress = addrCtrl.text.trim();
                _settings.shopPhone = phoneCtrl.text.trim();
              });
              await _saveSettings();
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  void _showGeminiSettingsDialog() {
    final keyCtrl = TextEditingController(text: _settings.geminiApiKey);
    final modelCtrl = TextEditingController(text: _settings.geminiModel);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Gemini AI Settings'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: keyCtrl, obscureText: true, decoration: const InputDecoration(labelText: 'Gemini API Key', hintText: 'AIza...', border: OutlineInputBorder())),
            const SizedBox(height: 12),
            TextField(controller: modelCtrl, decoration: const InputDecoration(labelText: 'Model Name', helperText: 'Update here if Google introduces a newer model', border: OutlineInputBorder())),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () async {
              setState(() {
                _settings.geminiApiKey = keyCtrl.text.trim();
                _settings.geminiModel = modelCtrl.text.trim().isEmpty ? 'gemini-2.5-flash' : modelCtrl.text.trim();
              });
              await _saveSettings();
              if (ctx.mounted) Navigator.pop(ctx);
              _showSnack('AI settings saved.');
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }
}
// END_OF_MAIN_DART
