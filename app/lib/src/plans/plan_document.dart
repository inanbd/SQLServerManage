import 'package:tsql_language/tsql_language.dart';

/// One showplan document (a `.sqlplan`): its XML and the parsed plan.
class PlanDocument {
  PlanDocument(this.xml);

  final String xml;

  ShowPlan? _plan;
  Object? _error;
  bool _parsed = false;

  /// The parsed plan, or `null` when parsing failed (see [error]).
  ShowPlan? get plan {
    _parse();
    return _plan;
  }

  Object? get error {
    _parse();
    return _error;
  }

  void _parse() {
    if (_parsed) return;
    _parsed = true;
    try {
      _plan = ShowPlan.parse(xml);
    } catch (e) {
      _error = e;
    }
  }
}
