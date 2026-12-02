import 'dart:convert';
import 'package:http/http.dart' as http;
import 'models.dart';

/// يجلب الأسعار من الصفحة الرئيسية https://ratesudan.com
/// (جدول «كل العملات»: السوق الموازي + أعلى سعر في البنوك)
/// احتياطي اختياري: API status.sd إذا مُرِّر مفتاح عند البناء STATUS_API_KEY
class RatesService {
  static const pageUrl = 'https://ratesudan.com/';
  static const apiUrl = 'https://status.sd/api/open/v1/currency';
  static const apiKey = String.fromEnvironment('STATUS_API_KEY');

  static const _headers = {
    'Accept-Language': 'ar',
    'User-Agent': 'Mozilla/5.0 (Flutter) SudanRates/1.0',
  };

  Future<RatesSnapshot> fetch() async {
    String pageError;
    try {
      final res = await http
          .get(Uri.parse(pageUrl), headers: _headers)
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) throw Exception('الموقع (${res.statusCode})');
      return parseHtml(utf8.decode(res.bodyBytes));
    } catch (e) {
      pageError = 'الموقع: ${e.toString().replaceFirst('Exception: ', '')}';
    }
    // احتياطي: الـ API فقط إذا وُجد مفتاح
    if (apiKey.isNotEmpty) {
      try {
        return await _fromApi();
      } catch (e) {
        throw Exception('$pageError\nAPI: ${e.toString().replaceFirst('Exception: ', '')}');
      }
    }
    throw Exception(pageError);
  }

  Future<RatesSnapshot> _fromApi() async {
    final res = await http.get(Uri.parse(apiUrl), headers: {
      'X-API-Key': apiKey,
      'Accept': 'application/json',
    }).timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
    return parseApi(jsonDecode(utf8.decode(res.bodyBytes)));
  }

  static const _codeKeys = ['code', 'currency', 'currency_code', 'symbol', 'iso'];
  static const _parallelKeys = ['parallel', 'parallel_rate', 'market', 'black_market', 'sell'];
  static const _bankKeys = ['bank', 'bank_rate', 'official', 'official_rate'];

  /// يقبل عدة أشكال للـ JSON: قائمة، أو {"data":[...]}، أو {"USD":{...}}
  static RatesSnapshot parseApi(dynamic data) {
    dynamic root = data;
    if (root is Map) {
      for (final k in ['data', 'rates', 'currencies', 'result']) {
        if (root[k] != null) {
          root = root[k];
          break;
        }
      }
    }
    final items = <String, Map>{};
    if (root is List) {
      for (final e in root) {
        if (e is Map) {
          final c = _pick(e, _codeKeys);
          if (c != null) items[c.toString().toUpperCase()] = e;
        }
      }
    } else if (root is Map) {
      root.forEach((k, v) {
        if (v is Map) items[k.toString().toUpperCase()] = v;
      });
    }
    final rates = <String, Rate>{};
    for (final c in currencies) {
      final e = items[c.code];
      if (e == null) continue;
      final p = _toDouble(_pick(e, _parallelKeys));
      final b = _toDouble(_pick(e, _bankKeys));
      if (p != null && b != null) rates[c.code] = Rate(c.code, p, b);
    }
    if (rates.isEmpty) throw const FormatException('تعذر قراءة استجابة الـ API');
    return RatesSnapshot(rates, DateTime.now());
  }

  static dynamic _pick(Map m, List<String> keys) {
    for (final k in keys) {
      if (m[k] != null) return m[k];
    }
    return null;
  }

  static double? _toDouble(dynamic v) {
    if (v is num) return v.toDouble();
    if (v is String) return double.tryParse(v.replaceAll(',', ''));
    return null;
  }

  /// يستخرج الأسعار من نص صفحة ratesudan.com. صف الجدول بعد إزالة الوسوم:
  /// «USD الدولار الأمريكي 12,430 ▲ +1.4٪ 34.4٪ 9,250 بنك المال المتحد»
  /// (وإذا لم يتوفر سعر البنك: «... — — سيُضاف قريباً»)
  static RatesSnapshot parseHtml(String html) {
    var t = html
        .replaceAll(RegExp(r'<!--[\s\S]*?-->'), '')
        .replaceAll(RegExp(r'<(script|style)[\s\S]*?</\1>', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'<[^>]+>'), ' ')
        .replaceAll('&nbsp;', ' ');
    t = _norm(t).replaceAll(RegExp(r'\s+'), ' ');

    const n = r'([\d,]+(?:\.\d+)?)';
    final nextRow = RegExp(r'\b[A-Z]{2,3} ?[\u0600-\u06FF]');
    final bankNum = RegExp('$n ?(?:بنك|مصرف)');

    final rates = <String, Rate>{};
    for (final c in currencies) {
      final name = RegExp.escape(_norm(c.nameAr));
      // الأفضل: صف الجدول (الرمز + الاسم + السعر)، ثم الاسم + السعر فقط
      final m = RegExp('\\b${c.code} ?$name ?$n').firstMatch(t) ??
          RegExp('$name ?$n').firstMatch(t);
      if (m == null) continue;
      final parallel = double.tryParse(m[1]!.replaceAll(',', ''));
      if (parallel == null || parallel <= 0) continue;

      // سعر البنك: أول رقم يليه اسم بنك، قبل بداية الصف التالي
      var seg = t.substring(m.end, (m.end + 120).clamp(0, t.length));
      final cut = nextRow.firstMatch(seg);
      if (cut != null) seg = seg.substring(0, cut.start);
      final bm = bankNum.firstMatch(seg);
      final bank = bm == null ? null : double.tryParse(bm[1]!.replaceAll(',', ''));

      rates[c.code] = bank != null && bank > 0
          ? Rate(c.code, parallel, bank)
          : Rate(c.code, parallel);
    }
    if (rates.isEmpty) throw const FormatException('تعذر قراءة الأسعار من الصفحة');
    return RatesSnapshot(rates, DateTime.now());
  }

  static String _norm(String s) => s.replaceAll(RegExp('[أإآ]'), 'ا').replaceAll('ى', 'ي');
  static double _num(String s) => double.parse(s.replaceAll(RegExp(r'[^\d.]'), ''));
}
