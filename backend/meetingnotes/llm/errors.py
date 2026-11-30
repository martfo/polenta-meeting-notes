class LMStudioUnavailable(Exception):
    """LM Studio is not reachable or has no model loaded. Stages that need it
    leave the summary pending rather than failing the meeting."""


class LMStudioTokenRejected(LMStudioUnavailable):
    """LM Studio requires an API token and the one sent (or none) was
    refused. A kind of unavailable, so every stage that waits for LM Studio
    waits for a valid token the same way."""


class LMStudioRequestFailed(Exception):
    """LM Studio answered but refused the request (a 4xx other than a token
    refusal), for example a model name it does not know. Not a kind of
    unavailable: retrying the same request would fail the same way, so the
    stage fails with LM Studio's reason instead of waiting."""
