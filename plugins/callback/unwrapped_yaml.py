#!/usr/bin/env python3
# Managed by ansible.cfg (stdout_callback = unwrapped_yaml).
#
# Same output as the default callback with callback_result_format = yaml, except that
# long strings are not wrapped at PyYAML's default width of 80 columns. Commands printed
# in debug messages stay on one line, so they can be copied as they are.

from __future__ import annotations

import textwrap

import yaml

from ansible.plugins.callback.default import CallbackModule as DefaultCallbackModule

DOCUMENTATION = r"""
name: unwrapped_yaml
type: stdout
short_description: Default stdout callback with YAML results that are not wrapped
description:
  - Behaves like the default stdout callback with C(callback_result_format = yaml).
  - Long string values are written on one line instead of being folded at 80 columns.
extends_documentation_fragment:
  - default_callback
  - result_format_callback
"""

# Width large enough that no string is folded.
UNWRAPPED_WIDTH = 100000


class CallbackModule(DefaultCallbackModule):
    CALLBACK_VERSION = 2.0
    CALLBACK_TYPE = "stdout"
    CALLBACK_NAME = "unwrapped_yaml"

    def _dump_results(self, result, indent=None, sort_keys=True, keep_invocation=False, serialize=True):
        if not serialize:
            return super()._dump_results(
                result, indent=indent, sort_keys=sort_keys, keep_invocation=keep_invocation, serialize=False
            )

        if self.get_option("result_format") != "yaml":
            return super()._dump_results(
                result, indent=indent, sort_keys=sort_keys, keep_invocation=keep_invocation
            )

        data = super()._dump_results(
            result, indent=indent, sort_keys=sort_keys, keep_invocation=keep_invocation, serialize=False
        )

        # Same pruning as the default callback when pretty_results is not false.
        if self.get_option("pretty_results") is not False and isinstance(data, dict):
            if "stdout" in data and "stdout_lines" in data:
                data["stdout_lines"] = "<omitted>"
            if "stderr" in data and "stderr_lines" in data:
                data["stderr_lines"] = "<omitted>"

        return "\n%s" % textwrap.indent(
            yaml.dump(
                data,
                allow_unicode=True,
                default_flow_style=False,
                indent=indent,
                width=UNWRAPPED_WIDTH,
            ),
            " " * (indent or 4),
        )
