#ifndef NACRE_H
#define NACRE_H

// All strings are NUL-terminated UTF-8. Functions are thread-safe.
// Returned strings are owned by the caller: release them with nacre_free.
// NULL means out of memory.

// request:  {"home": "/Users/me", "sources": ["/path/to/file-or-folder"]}
// response: {"hosts": [...], "files": [...], "editable": [...], "warnings": [...]}
//       or  {"error": "..."}
char *nacre_load(const char *request_json);

// request:  {"home": "...", "state_dir": "<no spaces>", "root": "...", "alias": "..."}
// response: {"display": "ssh ...", "launch": "..."} or {"error": "..."}
// May write a generated ssh config into state_dir.
char *nacre_command(const char *request_json);

// request:  {"query": "acme prod", "tags": ["web"], "hosts": [...]}
// response: {"matches": [2, 0]}: indexes into hosts, best match first.
char *nacre_search(const char *request_json);

// Adds a host to a config file, creating the file if needed.
// request:  {"home": "...", "file": "...", "alias": "...", and optionally
//            "hostname", "user", "port", "identity_file", "proxy_jump",
//            "folder", "tags"}; all strings
// response: {"line": 12} or {"error": "HostExists"}
char *nacre_add_host(const char *request_json);

// Reads what one Host block itself says, without inherited settings.
// request:  {"home": "...", "file": "...", "line": 12, "alias": "..."}
// response: {"fields": {"alias", "hostname", "user", "port", "identity_file",
//            "proxy_jump", "folder", "tags"}, "names": ["web1", "web2"]}
char *nacre_read_host(const char *request_json);

// Changes only the fields that differ between "before" and "after".
// request:  {"target": <as above>, "before": <fields>, "after": <fields>}
// response: {"jump_users": [...]}, hosts still jumping through the old name,
//           or {"error": "HostChanged"} if the file no longer matches "before"
char *nacre_edit_host(const char *request_json);

void nacre_free(char *string);

#endif
