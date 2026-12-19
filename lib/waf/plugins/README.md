# Rule exclusions shipped with cipi-waf

`wordpress-rule-exclusions-*.conf` are the OWASP CRS plugin for WordPress,
unchanged, from https://github.com/coreruleset/wordpress-rule-exclusions-plugin
(commit fc3f1696b25fabc2163628afa6a511cde1201716, plugin version 1.2.0),
under the Apache License 2.0 — see `LICENSE.wordpress-rule-exclusions`.

They are compiled into the binary and used for an app whose WAF has
`"preset": "wordpress"`: without them the Core Rule Set reads a post being
saved in wp-admin as an attack.
