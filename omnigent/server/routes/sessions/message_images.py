"""Bounded raster previews of images stored inside a visible message."""

from __future__ import annotations

import base64
import binascii

from fastapi import HTTPException
from starlette.responses import Response

from omnigent.entities import ConversationItem, MessageData

# Match the raster types and ceiling of the native session file preview.
_RASTER_TYPES = {"image/png", "image/jpeg", "image/gif", "image/webp", "image/heic", "image/tiff"}
_MAX_IMAGE_BYTES = 10 * 1024 * 1024


def message_image(item: ConversationItem | None, index: int) -> Response:
    """Return a single public message image after its session read has been authorized.

    :param item: The persisted item belonging to the requested session.
    :param index: Position in the original message's content array.
    :returns: The decoded raster bytes with a download-only response.
    :raises HTTPException: Missing or hidden image, unsafe format, malformed bytes or too large.
    """
    missing = HTTPException(404, "Message image unavailable.")
    if (
        item is None
        or not isinstance(item.data, MessageData)
        or item.data.is_meta
        or not 0 <= index < len(item.data.content)
    ):
        raise missing
    part = item.data.content[index]
    if part.get("type") not in ("input_image", "output_image", "image", "image_url") or any(
        part.get(flag) is True for flag in ("is_meta", "hidden", "is_hidden", "private")
    ):
        raise missing

    if isinstance(file_id := part.get("file_id"), str) and file_id:
        raise missing
    source = part.get("source")
    source = source if isinstance(source, dict) else {}
    url = part.get("image_url", part.get("url", source.get("url")))
    if isinstance(url, dict):
        url = url.get("url")
    if isinstance(url, str) and url[:5].lower() == "data:":
        # Inspect only the header before bounding or copying the base64 payload.
        comma = url.find(",", 5, 128)
        if comma < 0 or not url[5:comma].lower().endswith(";base64"):
            raise HTTPException(415, "Unsupported message image format.")
        media_type = url[5:comma].partition(";")[0]
        encoded, start = url, comma + 1
    else:
        media_type = part.get("media_type") or part.get("mime_type") or source.get("media_type")
        encoded, start = source.get("data", part.get("data")), 0
    if not isinstance(encoded, str) or not encoded[start : start + 1]:
        raise missing
    media_type = media_type.lower() if isinstance(media_type, str) else ""
    if media_type == "image/jpg":
        media_type = "image/jpeg"
    if media_type not in _RASTER_TYPES:
        raise HTTPException(415, "Unsupported message image format.")
    if len(encoded) - start > 4 * ((_MAX_IMAGE_BYTES + 2) // 3):
        raise HTTPException(413, "This image exceeds the preview size limit.")
    try:
        data = base64.b64decode(encoded[start:], validate=True)
    except (ValueError, binascii.Error) as exc:
        raise HTTPException(422, "Invalid message image data.") from exc
    if len(data) > _MAX_IMAGE_BYTES:
        raise HTTPException(413, "This image exceeds the preview size limit.")
    return Response(
        data,
        media_type=media_type,
        headers={
            "Cache-Control": "private, no-store",
            "Content-Disposition": "attachment",
            "Content-Security-Policy": "default-src 'none'; sandbox",
            "X-Content-Type-Options": "nosniff",
        },
    )
