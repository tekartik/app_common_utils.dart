import 'package:dart_mcp/client.dart';
import 'package:tekartik_app_agent/app_agent.dart';
import 'package:tekartik_app_agent_mcp/app_agent_mcp.dart';
import 'package:test/test.dart';

import 'src/mcp_test_client.dart';

void main() {
  test('a server of its own commands', () async {
    var registry = AgentCommands();
    AgentCommandsRegistration? opened;
    registry.add([
      AgentCommand(
        name: 'open',
        description: 'Opens: adds the command read.',
        run: (_) {
          opened ??= registry.add([
            AgentCommand(
              name: 'read',
              description: 'Reads.',
              readOnly: true,
              run: (_) => {'value': 1},
            ),
          ]);
          return true;
        },
      ),
      AgentCommand(
        name: 'close',
        description: 'Closes.',
        run: (_) {
          opened?.remove();
          opened = null;
          return true;
        },
      ),
    ]);
    var client = await McpTestClient.start(
      newServer: (channel) => AgentMcpServer(
        channel,
        connection: AgentLocalConnection(registry: registry),
        connectTools: false,
        syncInterval: null,
      ),
    );
    try {
      var tools = await client.tools();
      expect(tools, isNot(contains('app_connect')));
      expect(tools, isNot(contains('app_screenshot')));
      expect(tools, containsAll(['app_commands', 'app_run', 'open', 'close']));
      expect(await client.callJson('open'), isTrue);
      expect(await client.tools(), contains('read'));
      var annotations = {
        for (var tool in (await client.connection.listTools(
          ListToolsRequest(),
        )).tools)
          tool.name: tool.toolAnnotations?.readOnlyHint,
      };
      expect(annotations['read'], isTrue);
      expect(annotations['app_commands'], isTrue);
      expect(annotations['open'], isNull);
      expect(annotations['app_run'], isNull);
      expect(await client.callJson('read'), {'value': 1});
      await client.callJson('close');
      expect(await client.tools(), isNot(contains('read')));
    } finally {
      await client.close();
    }
  });
}
