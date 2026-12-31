// Starts `omen lsp`, tells it about the open files, and shows the mistakes that it finds.
// src/lsp.omen has the other side of this.

const childProcess = require('child_process');
const fs = require('fs');
const path = require('path');
const vscode = require('vscode');

// A server that keeps stopping isn't started again until the next change of the settings.
const maxRestarts = 5;
const restartWindow = 3 * 60 * 1000;

let output;
let mistakes;
let server;
let restarts = [];

function activate(context) {
  output = vscode.window.createOutputChannel('Omen');
  mistakes = vscode.languages.createDiagnosticCollection('omen');
  // For files that aren't open, such as after `git checkout`.
  const watcher = vscode.workspace.createFileSystemWatcher('**/*.omen');
  const filesChanged = () => server?.notify('workspace/didChangeWatchedFiles', { changes: [] });
  context.subscriptions.push(
    output, mistakes, watcher,
    watcher.onDidChange(filesChanged), watcher.onDidCreate(filesChanged), watcher.onDidDelete(filesChanged),
    vscode.workspace.onDidOpenTextDocument((document) => server?.open(document)),
    vscode.workspace.onDidChangeTextDocument((event) => server?.change(event.document)),
    vscode.workspace.onDidCloseTextDocument((document) => server?.close(document)),
    vscode.workspace.onDidChangeConfiguration((event) => { if (event.affectsConfiguration('omen')) restart(); }),
    vscode.workspace.onDidGrantWorkspaceTrust(restart),
    vscode.commands.registerCommand('omen.restart', restart),
  );
  start();
}

function deactivate() { return stop(); }

async function restart() {
  restarts = [];
  await stop();
  start();
}

async function stop() {
  const old = server;
  server = undefined;
  mistakes.clear();
  await old?.stop();
}

function start() {
  // The compiler can come from the folder that is open.
  if (server || !vscode.workspace.isTrusted) return;
  const command = compiler();
  server = new Server(command, (problem) => {
    server = undefined;
    mistakes.clear();
    if (problem.code === 'ENOENT') {
      const text = `Can't find the Omen compiler '${command}'. Set 'omen.path' to where it is.`;
      vscode.window.showWarningMessage(text, 'Open Settings').then((choice) => {
        if (choice) vscode.commands.executeCommand('workbench.action.openSettings', 'omen.path');
      });
      return;
    }
    output.appendLine(problem.message);
    const now = Date.now();
    restarts = restarts.filter((time) => now - time < restartWindow);
    if (restarts.length < maxRestarts) {
      restarts.push(now);
      start();
      return;
    }
    vscode.window.showErrorMessage("'omen lsp' keeps stopping, so there are no mistakes shown.", 'Show Output', 'Start Again')
      .then((choice) => {
        if (choice === 'Show Output') output.show();
        if (choice === 'Start Again') restart();
      });
  });
}

// What the settings say, or what was built in the folder that is open, or any `omen`.
function compiler() {
  const folders = (vscode.workspace.workspaceFolders ?? []).map((folder) => folder.uri.fsPath);
  const chosen = vscode.workspace.getConfiguration('omen').get('path');
  if (chosen) return chosen.includes('/') && folders.length > 0 ? path.resolve(folders[0], chosen) : chosen;
  const built = folders.map((folder) => path.join(folder, 'omen-out', 'omen'));
  return built.find((file) => fs.existsSync(file)) ?? 'omen';
}

const isOmen = (document) => document.languageId === 'omen' && ['file', 'untitled'].includes(document.uri.scheme);

class Server {
  // `ended` is called if it stops by itself.
  constructor(command, ended) {
    this.ended = ended;
    this.received = Buffer.alloc(0);
    this.nextId = 1;
    this.waiting = new Map();
    this.opened = new Set();

    const args = ['lsp'];
    const target = vscode.workspace.getConfiguration('omen').get('target');
    if (target) args.push('--target', target);
    output.appendLine(`starting ${command} ${args.join(' ')}`);
    this.child = childProcess.spawn(command, args, { stdio: 'pipe' });
    this.child.on('error', (error) => this.end(error));
    this.child.on('close', (code, signal) => this.end(new Error(`it stopped with ${signal ?? `exit code ${code}`}`)));
    // Writing to a server that just stopped. `close` follows.
    this.child.stdin.on('error', () => {});
    this.child.stderr.on('data', (data) => output.append(data.toString()));
    this.child.stdout.on('data', (data) => this.receive(data));

    this.request('initialize', { processId: process.pid, rootUri: null, capabilities: {} });
    this.notify('initialized', {});
    vscode.workspace.textDocuments.forEach((document) => this.open(document));
  }

  end(problem) {
    const ended = this.ended;
    this.ended = undefined;
    this.waiting.forEach((resolve) => resolve());
    this.waiting.clear();
    ended?.(problem);
  }

  async stop() {
    if (!this.ended) return;
    this.ended = undefined;
    const closed = new Promise((resolve) => this.child.once('close', resolve));
    const late = setTimeout(() => this.child.kill(), 2000);
    await this.request('shutdown');
    this.notify('exit');
    await closed;
    clearTimeout(late);
  }

  // ---- Messages ----

  send(message) {
    const text = JSON.stringify({ jsonrpc: '2.0', ...message });
    this.child.stdin.write(`Content-Length: ${Buffer.byteLength(text)}\r\n\r\n${text}`);
  }

  notify(method, params) { this.send({ method, params }); }

  request(method, params) {
    const id = this.nextId++;
    this.send({ id, method, params });
    return new Promise((resolve) => this.waiting.set(id, resolve));
  }

  receive(data) {
    this.received = Buffer.concat([this.received, data]);
    while (true) {
      const end = this.received.indexOf('\r\n\r\n');
      if (end < 0) return;
      const length = Number(/Content-Length: *(\d+)/i.exec(this.received.toString('latin1', 0, end))[1]);
      const start = end + 4;
      if (this.received.length < start + length) return;
      const message = JSON.parse(this.received.toString('utf8', start, start + length));
      this.received = this.received.subarray(start + length);
      if (message.method === 'textDocument/publishDiagnostics') {
        // Not from one that is being stopped.
        if (this.ended) show(message.params);
      } else if (this.waiting.has(message.id)) {
        this.waiting.get(message.id)(message.result);
        this.waiting.delete(message.id);
      }
    }
  }

  // ---- Files ----

  open(document) {
    const uri = document.uri.toString();
    if (!isOmen(document) || this.opened.has(uri)) return;
    this.opened.add(uri);
    this.notify('textDocument/didOpen', {
      textDocument: { uri, languageId: 'omen', version: document.version, text: document.getText() },
    });
  }

  change(document) {
    const uri = document.uri.toString();
    if (!this.opened.has(uri)) return;
    this.notify('textDocument/didChange', {
      textDocument: { uri, version: document.version },
      contentChanges: [{ text: document.getText() }],
    });
  }

  close(document) {
    const uri = document.uri.toString();
    if (this.opened.delete(uri)) this.notify('textDocument/didClose', { textDocument: { uri } });
  }
}

function show({ uri, diagnostics }) {
  mistakes.set(vscode.Uri.parse(uri), diagnostics.map((one) => {
    const mistake = new vscode.Diagnostic(range(one.range), one.message, vscode.DiagnosticSeverity.Error);
    mistake.source = one.source;
    mistake.relatedInformation = one.relatedInformation.map(({ location, message }) =>
      new vscode.DiagnosticRelatedInformation(new vscode.Location(vscode.Uri.parse(location.uri), range(location.range)), message));
    return mistake;
  }));
}

const range = ({ start, end }) => new vscode.Range(start.line, start.character, end.line, end.character);

module.exports = { activate, deactivate };
