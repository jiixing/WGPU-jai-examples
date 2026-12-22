# Unified post — Express

The server serves the Metals build and maps GET and POST /material.json
to the project folder. It validates the bounded raw request and renames
a temporary file into place. Default bind is 127.0.0.1:8082. The build
installs locked Express dependencies. Native smoke passed 110 checks
without leaks. Next verify real server reloads and failure handling in an
isolated directory without touching the user's material.
