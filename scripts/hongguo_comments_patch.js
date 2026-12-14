// 红果公开剧评与单集评论。协议参考 margbug01/MyDouyin 的 internal/hg/comments.go。
function commentOffset(cursor) {
  if (cursor === "") return 0;
  if (cursor.length > 8192) return -1;
  try {
    const info = JSON.parse(cursor);
    const session = mapString(info, "session_id");
    const offset = mapString(info, "offset");
    if (session && session.length <= 200 && /^[0-9]+$/.test(offset) && Number(offset) <= 10000000) return Number(offset);
  } catch (error) {}
  return -1;
}

function commentVideoId(seriesId, chapter) {
  const ids = danmakuIds({ dramaId: host.source + ":" + seriesId, chapter });
  if (!ids || chapter.id !== host.chapterId(seriesId, ids.video)) throw new Error("单集信息无效");
  return ids.video;
}

function comments(seriesId, scope, chapter, cursor) {
  const offset = commentOffset(cursor);
  if (!numericId(seriesId) || offset < 0) throw new Error("评论请求参数无效");
  let body;
  if (scope === "series") {
    body = {
      comment_source: 1, server_channel: 34, group_id: seriesId, group_type: 1,
      comment_type: 2, sort: 1, count: 10,
      business_param: { book_id: seriesId, need_count: true, real_level: 2, req_type: 0 },
    };
    if (cursor) body.cursor = cursor;
  } else if (scope === "episode") {
    body = {
      comment_source: 4, server_channel: 18, group_id: commentVideoId(seriesId, chapter), group_type: 30,
      comment_type: 4, sort: 1, need_count: true, count: 20, cursor, aid: 8662, compliance_status: 0,
      business_param: { book_id: seriesId, req_type: 0 },
    };
  } else {
    throw new Error("评论类型无效");
  }
  const result = appRequest("POST", "/novel/commentapi/comment/list/" + body.group_id + "/v1/", null, body, { comment: true, background: true });
  const data = nested(result, "data");
  const info = data.common_list_info || data.comment_list_info;
  if (!Array.isArray(data.data_list) && !(isRecord(info) && mapString(info, "total") === "0")) {
    throw new Error("红果评论数据格式无效");
  }
  const next = mapString(info, "cursor");
  const more = ["true", "1"].includes(mapString(info, "has_more"));
  const items = [];
  const seen = new Set();
  for (const row of anyList(data.data_list).slice(0, 100)) {
    const comment = nested(row, "comment");
    const common = nested(comment, "common");
    const expand = nested(comment, "expand");
    const group = mapString(common, "group_id");
    const book = mapString(expand, "book_id");
    const status = mapString(common, "status");
    if ((group && group !== body.group_id) || (book && book !== seriesId) || (status && status !== "1")) continue;
    const id = mapString(comment, "comment_id");
    const text = mapString(nested(common, "content"), "text");
    if (!id || id.length > 120 || !text || seen.has(id)) continue;
    seen.add(id);
    const stat = nested(comment, "stat");
    const likes = mapString(stat, "digg_count") || mapString(nested(row, "stat"), "digg_count") || mapString(expand, "digg_count") || mapString(common, "digg_count");
    items.push({
      id, text: truncate(text, 10000),
      author: truncate(mapString(nested(common, "user_info", "base_info"), "user_name"), 200),
      score: scope === "series" ? mapString(expand, "score") : "",
      likes: parseInteger(likes) || 0, replies: parseInteger(mapString(stat, "reply_count")) || 0,
      timestamp: parseInteger(mapString(common, "create_timestamp")) || 0,
    });
  }
  return { items, total: parseInteger(mapString(info, "total")) || 0, cursor: more && commentOffset(next) > offset ? next : "" };
}

// Reply cursors are decimal offsets, unlike the top-level JSON cursors.
function replyOffset(cursor) {
  if (cursor === "") return 0;
  return /^[0-9]{1,32}$/.test(cursor) && Number(cursor) <= 10000000 ? Number(cursor) : -1;
}

function replies(seriesId, scope, chapter, commentId, cursor) {
  const offset = replyOffset(cursor);
  if (!numericId(seriesId) || offset < 0 || !commentId || commentId.length > 120 ||
      commentId === "." || commentId === ".." || /[\\/\s]/.test(commentId)) {
    throw new Error("回复请求参数无效");
  }
  let body;
  if (scope === "series") {
    body = {
      comment_id: commentId, comment_source: 501, server_channel: 34, group_id: seriesId,
      group_type: 1, comment_type: 2, count: 10,
      business_param: { book_id: seriesId, need_count: !cursor, real_level: 2 },
    };
    if (cursor) body.cursor = cursor;
  } else if (scope === "episode") {
    body = {
      comment_id: commentId, comment_source: 504, server_channel: 18, group_id: commentVideoId(seriesId, chapter),
      group_type: 30, comment_type: 4, count: 10, cursor, aid: 8662, compliance_status: 0,
      business_param: { book_id: seriesId, need_count: false },
    };
  } else {
    throw new Error("评论类型无效");
  }
  const result = appRequest("POST", "/novel/commentapi/reply/list/" + encodeURIComponent(commentId) + "/v1/", null, body, { comment: true, background: true });
  const data = nested(result, "data");
  const parent = nested(data, "comment");
  const id = mapString(parent, "comment_id");
  const group = mapString(nested(parent, "common"), "group_id");
  const book = mapString(nested(parent, "expand"), "book_id");
  if ((id && id !== commentId) || (group && group !== body.group_id) || (book && book !== seriesId)) {
    throw new Error("回复与原评论不匹配");
  }
  const info = nested(data, "comment_list_info");
  if (!Array.isArray(data.reply_list) && mapString(info, "total") !== "0") throw new Error("红果回复数据格式无效");
  const next = mapString(info, "cursor");
  const more = ["true", "1"].includes(mapString(info, "has_more"));
  const items = [];
  const seen = new Set();
  for (const row of anyList(data.reply_list).slice(0, 100)) {
    if (!isRecord(row)) continue;
    const common = isRecord(row.Common) ? row.Common : row.common;
    const id = mapString(row, "reply_id");
    const text = mapString(nested(common, "content"), "text");
    if (!id || id.length > 120 || !text || seen.has(id)) continue;
    seen.add(id);
    const target = mapString(row, "reply_to_reply_id");
    items.push({
      id, text: truncate(text, 10000),
      author: truncate(mapString(nested(common, "user_info", "base_info"), "user_name"), 200),
      replyTo: target && target !== "0" ? truncate(mapString(nested(row, "reply_to_user_info", "base_info"), "user_name"), 200) : "",
      likes: parseInteger(mapString(nested(row, "stat"), "digg_count")) || 0,
      timestamp: parseInteger(mapString(common, "create_timestamp")) || 0,
    });
  }
  return { items, total: parseInteger(mapString(info, "total")) || 0, cursor: more && replyOffset(next) > offset ? next : "" };
}
