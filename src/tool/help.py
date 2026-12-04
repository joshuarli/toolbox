import argparse
from typing import override

FOOTER = """Maintained by Joshua Li: https://github.com/joshuarli/toolbox
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"""


class ReferenceFormatter(argparse.HelpFormatter):
    @override
    def _get_help_string(self, action: argparse.Action) -> str:
        description = action.help or ""
        details = []
        if action.required or (not action.option_strings and action.nargs not in ("?", "*")):
            details.append("required")
        if action.nargs in ("+", "*"):
            details.append("repeatable")
        if (action.option_strings or action.nargs in ("?", "*")) and action.default is not argparse.SUPPRESS and "default" not in description.lower():
            details.append("default: %(default)s")
        if details:
            description += " (" + "; ".join(details) + ")"
        return description


class CommandParser(argparse.ArgumentParser):
    def __init__(
        self,
        prog: str | None = None,
        description: str | None = None,
        formatter_class: type[argparse.HelpFormatter] = argparse.HelpFormatter,
        color: bool = True,
        example: str = "",
    ) -> None:
        self.example = example
        super().__init__(prog=prog, description=description, formatter_class=formatter_class, color=color)
        if self.prog != "tool":
            self.epilog = f"Examples: {self.example}  Full reference: tool --help."

    @override
    def format_help(self, formatter: argparse.HelpFormatter | None = None) -> str:
        if self.prog != "tool":
            return super().format_help(formatter)
        parts = [super().format_help(formatter).rstrip()]
        examples = []

        def visit(parser: argparse.ArgumentParser) -> None:
            for action in parser._actions:
                if not isinstance(action, argparse._SubParsersAction):
                    continue
                descriptions = {choice.dest: choice.help for choice in action._choices_actions}
                for name, child in action.choices.items():
                    formatter = ReferenceFormatter(prog=child.prog)
                    actions = [item for item in child._actions if not isinstance(item, argparse._HelpAction)]
                    formatter.add_usage(child.usage, actions, child._mutually_exclusive_groups)
                    formatter.add_text(child.description or descriptions.get(name))
                    formatter.start_section("arguments and options")
                    for item in child._actions:
                        if not isinstance(item, (argparse._HelpAction, argparse._SubParsersAction)):
                            formatter.add_argument(item)
                    formatter.end_section()
                    parts.append(formatter.format_help().rstrip())
                    examples.append(child.example)
                    visit(child)

        visit(self)
        parts.append("Examples:\n" + "\n".join(f"  {example}" for example in examples))
        parts.append(FOOTER)
        return "\n\n".join(parts) + "\n"
