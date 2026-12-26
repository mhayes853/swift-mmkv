// Serves this directory at http://localhost:8080/web/.
import { createReadStream } from "node:fs";
import { createServer } from "node:http";
import { extname, join, normalize } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL(".", import.meta.url));
const types = { ".html": "text/html", ".js": "text/javascript", ".wasm": "application/wasm" };

export function serve(port) {
  const server = createServer((request, response) => {
    let path = normalize(decodeURIComponent(new URL(request.url, "http://localhost").pathname));
    if (path.endsWith("/")) path += "index.html";
    const file = createReadStream(join(root, path));
    file.on("open", () => {
      response.setHeader("Content-Type", types[extname(path)] ?? "application/octet-stream");
      file.pipe(response);
    });
    file.on("error", () => response.writeHead(404).end());
  });
  return new Promise((resolve) => server.listen(port, "localhost", () => resolve(server)));
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  await serve(8080);
  console.log("http://localhost:8080/web/");
}
