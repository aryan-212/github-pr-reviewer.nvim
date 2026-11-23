"""Small stdio LSP fixture: test Neovim's native transport and workspace identity."""
import json
import sys

root = None

def send(message):
    body = json.dumps(message).encode()
    sys.stdout.buffer.write(f"Content-Length: {len(body)}\r\n\r\n".encode() + body)
    sys.stdout.buffer.flush()

while True:
    headers = {}
    while True:
        line = sys.stdin.buffer.readline()
        if not line:
            sys.exit(0)
        if line in (b"\n", b"\r\n"):
            break
        name, value = line.decode().split(":", 1)
        headers[name.lower()] = value.strip()
    message = json.loads(sys.stdin.buffer.read(int(headers["content-length"])))
    method, params = message.get("method"), message.get("params", {})
    result = None
    if method == "initialize":
        root = params["rootUri"]
        result = {"capabilities": {"textDocumentSync": 1, "definitionProvider": True,
            "referencesProvider": True, "hoverProvider": True, "documentSymbolProvider": True,
            "typeDefinitionProvider": True, "implementationProvider": True,
            "signatureHelpProvider": {"triggerCharacters": ["("]}}}
    elif method in ("textDocument/didOpen", "textDocument/didChange"):
        document = params["textDocument"].copy()
        if method == "textDocument/didChange":
            document["text"] = params["contentChanges"][0]["text"]
        send({"jsonrpc": "2.0", "method": "textDocument/publishDiagnostics", "params": {
            "uri": document["uri"], "diagnostics": [{"range": {
                "start": {"line": 0, "character": 0}, "end": {"line": 0, "character": 1}},
                "severity": 2, "message": document["text"].splitlines()[0]}]}})
    elif method in ("textDocument/definition", "textDocument/typeDefinition", "textDocument/implementation"):
        result = [{"uri": root + "/target.lua", "range": {"start": {"line": 0, "character": 0},
            "end": {"line": 0, "character": 8}}}]
    elif method == "textDocument/references":
        result = [{"uri": uri, "range": {"start": {"line": 0, "character": 0},
            "end": {"line": 0, "character": 1}}} for uri in (params["textDocument"]["uri"], root + "/target.lua")]
    elif method == "textDocument/hover":
        result = {"contents": {"kind": "markdown", "value": "Historical workspace helper"}}
    elif method == "textDocument/documentSymbol":
        result = [{"name": "helper", "kind": 12, "range": {"start": {"line": 0, "character": 0},
            "end": {"line": 0, "character": 8}}, "selectionRange": {
                "start": {"line": 0, "character": 0}, "end": {"line": 0, "character": 6}}}]
    elif method == "textDocument/signatureHelp":
        result = {"signatures": [{"label": "helper()"}], "activeSignature": 0, "activeParameter": 0}
    elif method == "exit":
        sys.exit(0)
    if "id" in message:
        send({"jsonrpc": "2.0", "id": message["id"], "result": result})
