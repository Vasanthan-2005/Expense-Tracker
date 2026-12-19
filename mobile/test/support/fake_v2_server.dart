import 'dart:convert';

/// Minimal in-memory implementation of the sync v2 protocol for unit tests.
/// (The real backend is exercised by sync_v2_e2e_test.dart.)
class FakeV2Server {
  final Map<String, Map<String, Object?>> records = {};
  final List<Map<String, Object?>> mutations = [];
  final List<String?> authHeaders = [];
  final Map<String, Map<String, Object?>> _results = {};
  final List<String> _log = []; // record keys in change order
  int statusOverride = 0;

  Iterable<Map<String, Object?>> pushed(String entity) => mutations.where((m) => m['entity'] == entity);

  Future<({int statusCode, String body})> handle(String method, Uri uri, Map<String, String> headers, String? body) async {
    authHeaders.add(headers['Authorization']);
    if (statusOverride != 0) return (statusCode: statusOverride, body: '{}');
    if (method == 'POST' && uri.path.endsWith('/api/sync/v2/push')) {
      final muts = ((jsonDecode(body!) as Map)['mutations'] as List).cast<Map>();
      final results = <Map<String, Object?>>[];
      for (final raw in muts) {
        final m = raw.cast<String, Object?>();
        final id = m['mutationId'] as String;
        if (_results.containsKey(id)) {
          results.add({..._results[id]!, 'replayed': true});
          continue;
        }
        mutations.add(m);
        final key = '${m['entity']}:${m['uid']}';
        final version = ((records[key]?['version'] as int?) ?? 0) + 1;
        records[key] = {'entity': m['entity'], 'uid': m['uid'], 'version': version, 'deleted': m['op'] == 'delete', 'data': m['data']};
        _log.add(key);
        final r = {'mutationId': id, 'entity': m['entity'], 'uid': m['uid'], 'status': 'applied', 'version': version};
        _results[id] = r;
        results.add(r);
      }
      return (statusCode: 200, body: jsonEncode({'ok': true, 'results': results}));
    }
    if (method == 'GET' && uri.path.endsWith('/api/sync/v2/pull')) {
      final since = int.tryParse(uri.queryParameters['cursor'] ?? '') ?? 0;
      final changes = <Map<String, Object?>>[];
      for (var i = since; i < _log.length; i++) {
        changes.add(records[_log[i]]!);
      }
      return (statusCode: 200, body: jsonEncode({'ok': true, 'changes': changes, 'cursor': '${_log.length}', 'hasMore': false}));
    }
    return (statusCode: 404, body: '{}');
  }
}
