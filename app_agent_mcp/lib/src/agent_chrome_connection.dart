import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:process_run/shell.dart'
    show Shell, ShellLinesController, ShellOptions;
import 'package:tekartik_app_agent/app_agent.dart';

import 'agent_app_connection.dart';

/// A Chrome DevTools protocol session on a page target (its web socket).
class _CdpSession {
  final WebSocket _socket;
  var _lastId = 0;
  final _pending = <int, Completer<Map<String, Object?>>>{};

  /// True once the socket is done (the page closed, Chrome gone) or closed:
  /// a request would never be answered.
  var _done = false;

  _CdpSession(this._socket) {
    _socket.listen(
      (data) {
        var message = jsonDecode(data as String) as Map<String, Object?>;
        var completer = _pending.remove(message['id']);
        if (completer == null) {
          return;
        }
        if (message['error'] case Map error) {
          completer.completeError(StateError('cdp: ${error['message']}'));
        } else {
          completer.complete(
            (message['result'] as Map?)?.cast<String, Object?>() ?? const {},
          );
        }
      },
      onDone: () {
        _done = true;
        for (var completer in _pending.values) {
          completer.completeError(StateError('cdp: page closed'));
        }
        _pending.clear();
      },
    );
  }

  static Future<_CdpSession> connect(String wsUrl) async =>
      _CdpSession(await WebSocket.connect(wsUrl));

  Future<Map<String, Object?>> send(
    String method, [
    Map<String, Object?> params = const {},
  ]) {
    if (_done) {
      return Future.error(StateError('cdp: page closed'));
    }
    var id = ++_lastId;
    var completer = _pending[id] = Completer<Map<String, Object?>>();
    _socket.add(jsonEncode({'id': id, 'method': method, 'params': params}));
    return completer.future;
  }

  Future<void> close() {
    _done = true;
    return _socket.close();
  }
}

/// The Chrome executables looked for on the PATH, after `CHROME_EXECUTABLE`.
const _chromeNames = [
  'google-chrome',
  'google-chrome-stable',
  'chromium',
  'chromium-browser',
];

const _macChrome =
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';

/// The Chrome executable: `CHROME_EXECUTABLE`, else the first of
/// google-chrome, chromium... on the PATH.
String agentChromeExecutable() {
  var env = Platform.environment['CHROME_EXECUTABLE'];
  if (env != null && env.isNotEmpty) {
    return env;
  }
  if (Platform.isMacOS && File(_macChrome).existsSync()) {
    return _macChrome;
  }
  if (Platform.isWindows) {
    for (var variable in [
      'PROGRAMFILES',
      'PROGRAMFILES(X86)',
      'LOCALAPPDATA',
    ]) {
      var dir = Platform.environment[variable];
      var file = File('$dir\\Google\\Chrome\\Application\\chrome.exe');
      if (dir != null && file.existsSync()) {
        return file.path;
      }
    }
  }
  var separator = Platform.isWindows ? ';' : ':';
  var suffix = Platform.isWindows ? '.exe' : '';
  for (var dir in (Platform.environment['PATH'] ?? '').split(separator)) {
    for (var name in _chromeNames) {
      var file = File('$dir${Platform.pathSeparator}$name$suffix');
      if (file.existsSync()) {
        return file.path;
      }
    }
  }
  throw StateError('Chrome not found: set CHROME_EXECUTABLE');
}

/// The page targets of the Chrome debugging endpoint [debugUrl]
/// (`http://127.0.0.1:9222`): `id`, `url`, `webSocketDebuggerUrl`...
Future<List<Map<String, Object?>>> agentChromePages(Uri debugUrl) async {
  var client = HttpClient();
  try {
    var request = await client.getUrl(debugUrl.resolve('/json/list'));
    var response = await request.close();
    var text = await utf8.decodeStream(response);
    return [
      for (var target in jsonDecode(text) as List)
        if ((target as Map)['type'] == 'page') target.cast<String, Object?>(),
    ];
  } finally {
    client.close();
  }
}

/// The commands of a web app (Flutter web, release builds included) opened
/// with `?agent`, through its js bridge (`window.tekartikAgent`) over the
/// Chrome DevTools protocol: a page of a Chrome started with
/// `--remote-debugging-port` ([connect]) or of a Chrome it starts
/// ([launch], headless by default). Also its semantics ids ([page]: ids,
/// tap, text, with `?agent` or `?semantics`) and its [screenshot].
class AgentChromeConnection implements AgentAppConnection {
  final _CdpSession _session;

  /// The page url when connected.
  final String url;

  final Process? _process;
  final Directory? _userDataDir;

  /// The driver of the semantics ids and of the js bridge of the page.
  late final page = AgentWebPage(evaluate);

  AgentChromeConnection._(
    this._session,
    this.url, {
    this._process,
    this._userDataDir,
  });

  /// Connects to the page of the Chrome debugging endpoint [debugUrl]
  /// (`http://127.0.0.1:9222`) whose url contains [page], the first page
  /// otherwise.
  static Future<AgentChromeConnection> connect(
    Uri debugUrl, {
    String? page,
  }) async {
    var pages = await agentChromePages(debugUrl);
    var target = pages.firstWhere(
      (target) => page == null || '${target['url']}'.contains(page),
      orElse: () => throw StateError(
        'no page${page == null ? '' : ' with $page'}, pages: '
        '${pages.map((target) => target['url']).join(', ')}',
      ),
    );
    var session = await _CdpSession.connect(
      target['webSocketDebuggerUrl'] as String,
    );
    var connection = AgentChromeConnection._(session, '${target['url']}');
    await connection._init();
    return connection;
  }

  /// Starts a Chrome (headless unless [headless] is false, [width] x
  /// [height], with [arguments] more) on [url] (with `?agent` for the
  /// commands) and connects to it.
  static Future<AgentChromeConnection> launch(
    Uri url, {
    bool headless = true,
    int width = 1280,
    int height = 800,
    String? executable,
    List<String> arguments = const [],
  }) async {
    var userDataDir = await Directory.systemTemp.createTemp('agent_chrome_');
    var started = await _startChrome(executable ?? agentChromeExecutable(), [
      if (headless) ...[
        '--headless=new',
        // WebGL for the Flutter renderers without a GPU.
        '--use-angle=swiftshader',
        '--enable-unsafe-swiftshader',
        '--hide-scrollbars',
      ],
      '--remote-debugging-port=0',
      '--user-data-dir=${userDataDir.path}',
      '--no-first-run',
      '--no-default-browser-check',
      '--window-size=$width,$height',
      ...arguments,
      url.toString(),
    ]);
    var process = started.process;
    try {
      var devTools = Completer<Uri>();
      started.stderrLines.listen((line) {
        var match = RegExp(
          r'DevTools listening on (ws://\S+)',
        ).firstMatch(line);
        if (match != null && !devTools.isCompleted) {
          devTools.complete(Uri.parse(match.group(1)!));
        }
      });
      var browserWs = await devTools.future.timeout(
        const Duration(seconds: 30),
      );
      var debugUrl = Uri(
        scheme: 'http',
        host: browserWs.host,
        port: browserWs.port,
      );
      var pages = await agentChromePages(debugUrl);
      var target = pages.first;
      var session = await _CdpSession.connect(
        target['webSocketDebuggerUrl'] as String,
      );
      var connection = AgentChromeConnection._(
        session,
        url.toString(),
        process: process,
        userDataDir: userDataDir,
      );
      await connection._init();
      return connection;
    } catch (_) {
      process.kill();
      await _deleteDir(userDataDir);
      rethrow;
    }
  }

  /// Starts [executable] on a shell of process_run (no input, its output
  /// read as lines, not kept): the process, as the shell gives it, and the
  /// lines of its error output (where Chrome says its DevTools port).
  static Future<({Process process, Stream<String> stderrLines})> _startChrome(
    String executable,
    List<String> arguments,
  ) async {
    var out = ShellLinesController(
      encoding: const Utf8Codec(allowMalformed: true),
    );
    var err = ShellLinesController(
      encoding: const Utf8Codec(allowMalformed: true),
    );
    var started = Completer<Process>();
    unawaited(
      Shell(
            options: ShellOptions(
              stdin: const Stream<List<int>>.empty(),
              stdout: out.sink,
              stderr: err.sink,
              stdoutEncoding: const Utf8Codec(allowMalformed: true),
              stderrEncoding: const Utf8Codec(allowMalformed: true),
              verbose: false,
              throwOnError: false,
            ),
          )
          .runExecutableArguments(
            executable,
            arguments,
            onProcess: started.complete,
          )
          .then<void>(
            (_) {},
            onError: (Object error, StackTrace stackTrace) {
              // It could not start.
              if (!started.isCompleted) {
                started.completeError(error, stackTrace);
              }
            },
          )
          .whenComplete(() {
            out.close();
            err.close();
          }),
    );
    out.stream.drain<void>().ignore();
    return (process: await started.future, stderrLines: err.stream);
  }

  static Future<void> _deleteDir(Directory dir) async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {
      // Chrome may still hold a file.
    }
  }

  Future<void> _init() async {
    await _session.send('Runtime.enable');
    await _session.send('Page.enable');
  }

  @override
  String get description =>
      '${_process == null ? 'chrome' : 'launched chrome'} page $url';

  /// Evaluates the javascript [expression] in the page, returns its json
  /// value (see [AgentEvaluate]).
  Future<Object?> evaluate(
    String expression, {
    bool awaitPromise = false,
  }) async {
    var result = await _session.send('Runtime.evaluate', {
      'expression': expression,
      'returnByValue': true,
      'awaitPromise': awaitPromise,
    });
    if (result['exceptionDetails'] case Map details) {
      var exception = details['exception'] as Map?;
      throw StateError('js: ${exception?['description'] ?? details['text']}');
    }
    return (result['result'] as Map?)?['value'];
  }

  /// Waits up to [timeout] for the js bridge of the app (loaded with
  /// `?agent`).
  Future<void> waitForCommands({
    Duration timeout = const Duration(seconds: 30),
  }) async {
    var stopwatch = Stopwatch()..start();
    while (!await page.hasCommands()) {
      if (stopwatch.elapsed > timeout) {
        throw TimeoutException(
          'no window.$agentBridgeName: is the app opened with ?agent '
          '(?agent=<key> for a release build) and does '
          'it call agentInit?',
          timeout,
        );
      }
      await Future<void>.delayed(page.pollInterval);
    }
  }

  @override
  Future<List<Map<String, Object?>>> commands() async {
    await waitForCommands();
    return agentCommandsFromJson(
      await evaluate('window.$agentBridgeName.commands()'),
    );
  }

  @override
  Future<AgentCommandResult> run(
    String name, [
    Map<String, Object?>? args,
  ]) async {
    await waitForCommands();
    return agentCommandResultFromJson(
      await evaluate(
        'window.$agentBridgeName.run(${jsonEncode(name)}, '
        '${jsonEncode(args ?? const <String, Object?>{})})',
        awaitPromise: true,
      ),
    );
  }

  /// The focused text field of the page (an `input` or a `textarea`, in a
  /// shadow root too), null when none: `password` (true for a password
  /// field), `length` and `value` (null for a password field).
  Future<Map<String, Object?>?> focusedField() async {
    var value = await evaluate(_focusedFieldScript('field'));
    return (value as Map?)?.cast<String, Object?>();
  }

  /// Types [text] in the focused field of the page, as typed (input events,
  /// Chrome `Input.insertText`): the field of the semantics [id] when given
  /// (tapped, then a focused field awaited [timeout] at most), its text
  /// replaced when [clear] (selected first; an empty [text] clears it),
  /// then the Enter key when [submit]. Returns the field after
  /// ([focusedField]), the one focused before Enter.
  ///
  /// Throws when no text field is focused.
  Future<Map<String, Object?>> type(
    String text, {
    String? id,
    bool clear = false,
    bool submit = false,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    if (id != null) {
      await page.tap(id, timeout: timeout);
      var stopwatch = Stopwatch()..start();
      // The focused field must be the one of the element (Flutter focuses
      // the input of its semantics node after the tap, a previous field
      // may still be focused meanwhile): its input focused if not, any
      // focused field for an element without one.
      while (true) {
        var state = await evaluate(_focusInputScript(id));
        if ((state == 'in' || state == 'no-input') &&
            await focusedField() != null) {
          break;
        }
        if (stopwatch.elapsed > timeout) {
          throw StateError('no text field focused after tapping $id');
        }
        await Future<void>.delayed(page.pollInterval);
      }
    } else if (await focusedField() == null) {
      throw StateError('no text field focused: give the id of the field');
    }
    if (clear) {
      await evaluate(_focusedFieldScript('field.select()'));
      if (text.isEmpty) {
        await pressKey('Backspace');
      }
    }
    if (text.isNotEmpty) {
      await _session.send('Input.insertText', {'text': text});
    }
    // The app reads the input events.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    var field = await focusedField() ?? const <String, Object?>{};
    if (submit) {
      await pressKey('Enter');
    }
    return field;
  }

  /// Presses and releases [key], one of [agentChromeKeys] (`Enter`, `Tab`,
  /// `Escape`, `Backspace`, `Delete`).
  Future<void> pressKey(String key) async {
    var info =
        agentChromeKeys[key] ??
        (throw ArgumentError.value(
          key,
          'key',
          'one of ${agentChromeKeys.keys.join(', ')}',
        ));
    // A key without text goes down raw: its editing action (Backspace
    // deleting) runs then, as Puppeteer does.
    var down = info.text == null ? 'rawKeyDown' : 'keyDown';
    for (var type in [down, 'keyUp']) {
      await _session.send('Input.dispatchKeyEvent', {
        'type': type,
        'key': key,
        'code': key,
        'windowsVirtualKeyCode': info.keyCode,
        'nativeVirtualKeyCode': info.keyCode,
        if (type == 'keyDown') 'text': info.text,
      });
    }
  }

  /// Opens [url] in the page.
  Future<void> navigate(Uri url) async {
    await _session.send('Page.navigate', {'url': url.toString()});
  }

  /// A png screenshot of the page, base64.
  Future<String> screenshot() async =>
      (await _session.send('Page.captureScreenshot', {'format': 'png'}))['data']
          as String;

  @override
  Future<void> close() async {
    await _session.close();
    var process = _process;
    if (process != null) {
      process.kill();
      await process.exitCode.timeout(
        const Duration(seconds: 10),
        onTimeout: () {
          process.kill(ProcessSignal.sigkill);
          return -1;
        },
      );
    }
    if (_userDataDir case var dir?) {
      await _deleteDir(dir);
    }
  }
}

/// The keys of [AgentChromeConnection.pressKey]: their key code and the
/// text a key down types.
const agentChromeKeys = <String, ({int keyCode, String? text})>{
  'Enter': (keyCode: 13, text: '\r'),
  'Tab': (keyCode: 9, text: null),
  'Escape': (keyCode: 27, text: null),
  'Backspace': (keyCode: 8, text: null),
  'Delete': (keyCode: 46, text: null),
};

/// A script finding the focused text field of the page (`field`: an `input`
/// or a `textarea`, in a shadow root too), running [action] on it, then
/// returning `{password, length, value}` (no value for a password field);
/// null when none.
String _focusedFieldScript(String action) =>
    '''
(() => {
  let field = document.activeElement;
  while (field && field.shadowRoot && field.shadowRoot.activeElement) {
    field = field.shadowRoot.activeElement;
  }
  if (!(field instanceof HTMLInputElement ||
      field instanceof HTMLTextAreaElement)) {
    return null;
  }
  $action;
  const password = field instanceof HTMLInputElement &&
      field.type === 'password';
  return {
    password: password,
    length: field.value.length,
    value: password ? null : field.value,
  };
})()''';

/// A script checking the focus is in the element of the semantics [id]:
/// `in` when it is, else its input (the element itself or an `input` or a
/// `textarea` in it) focused: `focused`; `no-input` for an element without
/// one, `none` when the element is not there.
String _focusInputScript(String id) =>
    '''
(() => {
  const element = document.querySelector(
      ${jsonEncode('[flt-semantics-identifier=${jsonEncode(id)}]')});
  if (!element) {
    return 'none';
  }
  let active = document.activeElement;
  while (active && active.shadowRoot && active.shadowRoot.activeElement) {
    active = active.shadowRoot.activeElement;
  }
  if (active && (active === element || element.contains(active))) {
    return 'in';
  }
  const input = element.matches('input, textarea')
      ? element : element.querySelector('input, textarea');
  if (!input) {
    return 'no-input';
  }
  input.focus();
  return 'focused';
})()''';
