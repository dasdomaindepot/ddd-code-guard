"""Gemeinsame GitLab-CI-Vererbung für den Lint und Hausregel R5."""


def extends_names(job, *, strict=False):
    """Liefert Elternnamen; R5 behält seine tolerante Klassifizierung."""
    value = job.get("extends")
    if value is None:
        return []
    if isinstance(value, str):
        value = [value]
    if strict and (
        not isinstance(value, list)
        or any(not isinstance(name, str) or not name for name in value)
    ):
        raise ValueError("extends erwartet einen Jobnamen oder eine Liste von Jobnamen")
    return [str(name) for name in value] if isinstance(value, list) else []
