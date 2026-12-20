import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:matrix/matrix_api_lite.dart';

class UrlTrackingParametersCleaner {
  static Map<String, UrlParameterRule> parameterRules = {};

  static Future<void> init() async {
    var data = await rootBundle.loadString('assets/data/clearurls.json');
    var json = jsonDecode(data);

    var providers = json["providers"] as Map<String, dynamic>;

    for (var key in providers.entries) {
      parameterRules[key.key] = UrlParameterRule.fromJson(
          key.value as Map<String, dynamic>, key.key)!;
    }
  }

  static Future<Uri> cleanTrackingParameters(Uri uri) async {
    if (parameterRules.isEmpty) await init();

    Uri? result = uri;
    for (var value in parameterRules.values) {
      result = value.process(result!);

      if (result == null) {
        throw Exception("Uri processing returned null");
      }
    }

    return result!;
  }
}

class UrlParameterRule {
  /// The urlPattern is a regular expression, that must match every URL that should be affected by the specified rules, exceptions, or redirections of the provider.
  String urlPattern;

  String label;

  /// The completeProvider is a boolean, that determines if every URL that matches the urlPattern will be blocked. If you want to specify rules, exceptions, and/or redirections, the value of completeProvider must be false
  bool completeProvider;

  List<String>? rules;

  List<String>? referralMarketing;

  /// The exceptions property is also a JSON array. Every element in this array is a regular expression, that matches a URL. If ClearURLs found a URL, that matches an exception, no further processing on this URL is done.
  List<String>? exceptions;

  List<String>? rawRules;

  List<String>? redirections;

  bool? forceRedirection;

  UrlParameterRule({
    required this.urlPattern,
    required this.label,
    required this.completeProvider,
    this.rules,
    this.referralMarketing,
    this.exceptions,
    this.rawRules,
    this.redirections,
    this.forceRedirection,
  });

  static UrlParameterRule? fromJson(Map<String, dynamic> data, String label) {
    var urlPattern = data["urlPattern"] as String;
    var completeProvider = data["completeProvider"] as bool;

    return UrlParameterRule(
      urlPattern: urlPattern,
      label: label,
      completeProvider: completeProvider,
      rules: data.tryGetList<String>("rules"),
      referralMarketing: data.tryGetList<String>("rules"),
      exceptions: data.tryGetList<String>("exceptions"),
      rawRules: data.tryGetList<String>("rawRules"),
      redirections: data.tryGetList<String>("redirections"),
      forceRedirection: data.tryGet<bool>("forceRedirection"),
    );
  }

  late final RegExp _urlRegExp = RegExp(urlPattern);
  late final List<RegExp>? _exceptionRegExps =
      exceptions?.map(RegExp.new).toList(growable: false);
  late final List<RegExp>? _rawRuleRegExps =
      rawRules?.map(RegExp.new).toList(growable: false);
  late final List<RegExp>? _ruleRegExps =
      rules?.map((r) => RegExp("^$r\$")).toList(growable: false);

  Uri? process(Uri uri) {
    var str = uri.toString();
    if (!_urlRegExp.hasMatch(str)) {
      return uri;
    }

    final exceptionRegExps = _exceptionRegExps;
    if (exceptionRegExps != null) {
      for (var i = 0; i < exceptionRegExps.length; i++) {
        if (exceptionRegExps[i].hasMatch(str)) {
          print("[$label] Skipping ${uri} due to exception: ${exceptions![i]}");
          return uri;
        }
      }
    }

    final rawRuleRegExps = _rawRuleRegExps;
    var modifiedRaw = false;
    if (rawRuleRegExps != null) {
      for (var rule in rawRuleRegExps) {
        final next = str.replaceAll(rule, "");
        if (!identical(next, str)) {
          str = next;
          modifiedRaw = true;
        }
      }
    }

    var result = modifiedRaw ? Uri.parse(str) : uri;

    final ruleRegExps = _ruleRegExps;
    if (ruleRegExps != null && result.queryParameters.isNotEmpty) {
      Map<String, String>? params;
      for (var param in result.queryParameters.keys) {
        for (var regex in ruleRegExps) {
          if (regex.hasMatch(param)) {
            params ??= Map<String, String>.from(result.queryParameters);
            params.remove(param);
            break;
          }
        }
      }
      if (params != null) {
        result = result.replace(queryParameters: params);
      }
    }

    return Uri(
      scheme: result.scheme,
      userInfo: result.userInfo,
      host: result.host,
      port: result.port,
      path: result.path,
      queryParameters:
          result.queryParameters.isEmpty ? null : result.queryParameters,
      fragment: result.fragment.isEmpty ? null : result.fragment,
    );
  }
}
