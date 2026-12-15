@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:dart_mcp/client.dart';
import 'package:tekartik_app_agent_mcp/app_agent_mcp.dart';
import 'package:test/test.dart';

import 'src/mcp_test_client.dart';

/// A page with a js bridge as `agentInit` installs it, semantics ids, a
/// text field (Enter writes its value in `submitted`) and a password field.
const _html = '''
<!doctype html>
<html><body>
<div flt-semantics-identifier="hello" onclick="this.textContent = 'tapped'">Hello</div>
<div flt-semantics-identifier="name"><input id="name" value="old"></div>
<div flt-semantics-identifier="secret"><input type="password"></div>
<div flt-semantics-identifier="submitted"></div>
<script>
document.getElementById('name').addEventListener('keydown', (event) => {
  if (event.key === 'Enter') {
    document.querySelector('[flt-semantics-identifier="submitted"]')
        .textContent = 'submitted ' + event.target.value;
  }
});
window.tekartikAgent = {
  commands: () => [{
    name: 'echo',
    description: 'Returns [text].',
    inputSchema: {type: 'object', properties: {text: {type: 'string'}}}
  }],
  run: async (name, args) => name === 'echo'
    ? {ok: true, result: args.text}
    : {ok: false, error: 'unknown command ' + name}
};
</script>
</body></html>
''';

final _url = Uri.dataFromString(_html, mimeType: 'text/html');

const _ids = ['hello', 'name', 'secret', 'submitted'];

String? _noChrome() {
  try {
    agentChromeExecutable();
    return null;
  } catch (e) {
    return '$e';
  }
}

void main() {
  var skip = _noChrome();

  test('chrome connection', () async {
    var connection = await AgentChromeConnection.launch(
      _url,
      // The CI runners may refuse the Chrome sandbox.
      arguments: [if (Platform.environment['CI'] == 'true') '--no-sandbox'],
    );
    try {
      expect(
        [for (var command in await connection.commands()) command['name']],
        ['echo'],
      );
      expect((await connection.run('echo', {'text': 'hi'})).result, 'hi');
      expect((await connection.run('none')).error, 'unknown command none');
      expect(await connection.page.ids(), _ids);
      await connection.page.tap('hello');
      expect(await connection.page.text('hello'), 'tapped');

      // Typing: nothing focused yet.
      expect(await connection.focusedField(), isNull);
      await expectLater(connection.type('lost'), throwsStateError);
      // The field of an id, its text replaced.
      expect(await connection.type('new', id: 'name', clear: true), {
        'password': false,
        'length': 3,
        'value': 'new',
      });
      // The focused one, appended, then Enter.
      expect(
        (await connection.type(' text', submit: true))['value'],
        'new text',
      );
      expect(await connection.page.text('submitted'), 'submitted new text');
      // Cleared.
      expect((await connection.type('', clear: true))['value'], '');
      // A password: its length only.
      expect(await connection.type('s3cret', id: 'secret'), {
        'password': true,
        'length': 6,
        'value': null,
      });
      expect(base64Decode(await connection.screenshot()), isNotEmpty);
    } finally {
      await connection.close();
    }
  }, skip: skip);

  test('mcp server on a page', () async {
    var client = await McpTestClient.start();
    try {
      var connected =
          (await client.callJson('app_connect', {'open': _url.toString()}))
              as Map;
      expect(connected['commands'], ['echo']);
      expect(await client.callJson('echo', {'text': 'hi'}), 'hi');
      expect(await client.callJson('app_ids'), _ids);
      expect(
        await client.callJson('app_type', {
          'id': 'name',
          'text': 'mcp',
          'clear': true,
          'submit': true,
        }),
        {
          'field': {'password': false, 'length': 3, 'value': 'mcp'},
          'ids': _ids,
        },
      );
      var screenshot = await client.call('app_screenshot');
      expect((screenshot.content.single as ImageContent).mimeType, 'image/png');
    } finally {
      await client.close();
    }
  }, skip: skip);
}
