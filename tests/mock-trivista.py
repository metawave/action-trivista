#!/usr/bin/env python3
"""Mock of Trivista's upload API for tests: records each request as JSON in --record and answers as --status says.

--status is a comma-separated list of statuses, one per request; the last one repeats. A status of 0 drops the
connection instead of answering. Usage: mock-trivista.py PORT RECORD STATUS
"""
import json
import sys
from email.parser import BytesParser
from email.policy import HTTP
from http.server import BaseHTTPRequestHandler, HTTPServer

port, record, statuses = int(sys.argv[1]), sys.argv[2], [int(s) for s in sys.argv[3].split(",")]
requests = 0


def parts(content_type, body):
    message = BytesParser(policy=HTTP).parsebytes(b"Content-Type: " + content_type.encode() + b"\r\n\r\n" + body)
    fields = {}
    for part in message.iter_parts():
        name = part.get_param("name", header="content-disposition")
        content = part.get_payload(decode=True)
        if part.get_filename() is not None:
            fields[name] = {"filename": part.get_filename(), "size": len(content), "content": content.decode()}
        else:
            fields[name] = content.decode()
    return fields


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        global requests
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        status = statuses[min(requests, len(statuses) - 1)]
        requests += 1
        with open(record, "a") as out:
            out.write(json.dumps({
                "path": self.path,
                "authorization": self.headers.get("Authorization"),
                "fields": parts(self.headers.get("Content-Type", ""), body),
            }) + "\n")
        if status == 0:
            self.close_connection = True
            self.connection.close()
            return
        answer = {"url": "https://trivista.example/answer"} if status in (200, 201) else {"error": f"mock refused with {status}"}
        data = json.dumps(answer).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        pass


HTTPServer(("127.0.0.1", port), Handler).serve_forever()
