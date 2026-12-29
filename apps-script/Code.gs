/**
 * Read-only Gmail web app. One endpoint: POST a JSON body {op, ...}, get JSON back.
 * Uses only the Gmail advanced service (Gmail API v1) with the gmail.readonly scope.
 * The web app is deployed "Execute as: Me" and "Who has access: Only myself", so Google
 * rejects any caller whose OAuth token is not the owner's.
 */

var DEFAULT_LIST_MAX = 25;
var MAX_LIST_MAX = 100;
// Characters of base64 returned per call for raw and attachment ops. Must be a multiple of 4.
var DEFAULT_CHUNK = 6 * 1024 * 1024;
var HEADER_NAMES = ['From', 'To', 'Cc', 'Bcc', 'Subject', 'Date', 'Message-ID'];

/** Run once from the editor (function picker) to grant the gmail.readonly consent. Reads the label list only. */
function authorize() {
  var n = Gmail.Users.Labels.list('me').labels.length;
  Logger.log('authorized, labels: ' + n);
  return n;
}

function doGet() {
  return json_({ ok: true, service: 'gmail-gas-mcp' });
}

function doPost(e) {
  try {
    var req = JSON.parse((e && e.postData && e.postData.contents) || '{}');
    var handler = OPS[req.op];
    if (!handler) {
      return json_({ ok: false, error: 'unknown op: ' + req.op });
    }
    return json_({ ok: true, result: handler(req) });
  } catch (err) {
    return json_({ ok: false, error: String((err && err.message) || err) });
  }
}

var OPS = {
  ping: function () {
    return { pong: true };
  },
  labels: opLabels_,
  list: opList_,
  get: opGet_,
  thread: opThread_,
  raw: opRaw_,
  attachment: opAttachment_
};

function json_(obj) {
  return ContentService.createTextOutput(JSON.stringify(obj)).setMimeType(ContentService.MimeType.JSON);
}

function opLabels_() {
  var res = Gmail.Users.Labels.list('me');
  return (res.labels || []).map(function (l) {
    return { id: l.id, name: l.name, type: l.type };
  });
}

function opList_(req) {
  var max = Math.min(Math.max(parseInt(req.maxResults, 10) || DEFAULT_LIST_MAX, 1), MAX_LIST_MAX);
  var params = { maxResults: max };
  if (req.q) params.q = String(req.q);
  if (req.pageToken) params.pageToken = String(req.pageToken);
  if (req.labelIds && req.labelIds.length) params.labelIds = req.labelIds;
  if (req.includeSpamTrash) params.includeSpamTrash = true;
  var page = Gmail.Users.Messages.list('me', params);
  var items = (page.messages || []).map(function (m) {
    var msg = Gmail.Users.Messages.get('me', m.id, {
      format: 'full',
      fields:
        'id,threadId,labelIds,snippet,internalDate,' +
        'payload(headers,mimeType,filename,body/attachmentId,' +
        'parts(filename,mimeType,body/attachmentId,' +
        'parts(filename,mimeType,body/attachmentId,' +
        'parts(filename,mimeType,body/attachmentId,' +
        'parts(filename,mimeType,body/attachmentId)))))'
    });
    return {
      id: msg.id,
      threadId: msg.threadId,
      date: headerValue_(msg.payload, 'Date') || dateFromInternal_(msg.internalDate),
      from: headerValue_(msg.payload, 'From'),
      to: headerValue_(msg.payload, 'To'),
      subject: headerValue_(msg.payload, 'Subject'),
      snippet: msg.snippet,
      labelIds: msg.labelIds || [],
      hasAttachments: collectAttachments_(msg.payload).length > 0
    };
  });
  return {
    messages: items,
    nextPageToken: page.nextPageToken || null,
    resultSizeEstimate: page.resultSizeEstimate || 0
  };
}

function opGet_(req) {
  requireString_(req.id, 'id');
  var msg = Gmail.Users.Messages.get('me', req.id, { format: 'full' });
  return describeMessage_(msg);
}

function opThread_(req) {
  requireString_(req.id, 'id');
  var thread = Gmail.Users.Threads.get('me', req.id, { format: 'full' });
  return {
    id: thread.id,
    messages: (thread.messages || []).map(describeMessage_)
  };
}

function opRaw_(req) {
  requireString_(req.id, 'id');
  var msg = Gmail.Users.Messages.get('me', req.id, { format: 'raw', fields: 'id,raw,sizeEstimate' });
  return chunk_(toBase64Url_(msg.raw), req);
}

function opAttachment_(req) {
  requireString_(req.messageId, 'messageId');
  requireString_(req.attachmentId, 'attachmentId');
  var att = Gmail.Users.Messages.Attachments.get('me', req.messageId, req.attachmentId);
  return chunk_(toBase64Url_(att.data), req);
}

// The Gmail advanced service hands base64 fields (body data, raw, attachment data) to the script as byte arrays;\n// the bridge wants base64url text. Slice by characters, in multiples of 4.
function chunk_(data, req) {
  var offset = Math.max(parseInt(req.offset, 10) || 0, 0);
  var limit = parseInt(req.limit, 10) || DEFAULT_CHUNK;
  limit = Math.max(4, limit - (limit % 4));
  offset = offset - (offset % 4);
  var slice = data.substr(offset, limit);
  return {
    data: slice,
    offset: offset,
    totalLength: data.length,
    done: offset + slice.length >= data.length
  };
}

function toBytes_(value) {
  if (typeof value === 'string') {
    while (value.length % 4) value += '=';
    return Utilities.base64DecodeWebSafe(value);
  }
  return value || [];
}

function toBase64Url_(value) {
  if (!value) return '';
  return typeof value === 'string' ? value : Utilities.base64EncodeWebSafe(value);
}

function requireString_(value, name) {
  if (typeof value !== 'string' || !value) throw new Error('missing parameter: ' + name);
}

function describeMessage_(msg) {
  var payload = msg.payload || {};
  var texts = [];
  var htmls = [];
  collectBodies_(payload, texts, htmls);
  var body;
  var bodyFormat;
  if (texts.length) {
    body = texts.join('\n\n');
    bodyFormat = 'text';
  } else if (htmls.length) {
    body = htmlToText_(htmls.join('\n'));
    bodyFormat = 'html-converted';
  } else {
    body = '';
    bodyFormat = 'empty';
  }
  return {
    id: msg.id,
    threadId: msg.threadId,
    date: headerValue_(payload, 'Date') || dateFromInternal_(msg.internalDate),
    from: headerValue_(payload, 'From'),
    to: headerValue_(payload, 'To'),
    cc: headerValue_(payload, 'Cc'),
    subject: headerValue_(payload, 'Subject'),
    messageIdHeader: headerValue_(payload, 'Message-ID'),
    labelIds: msg.labelIds || [],
    snippet: msg.snippet,
    bodyFormat: bodyFormat,
    body: body,
    attachments: collectAttachments_(payload)
  };
}

function headerValue_(payload, name) {
  var headers = (payload && payload.headers) || [];
  var lower = name.toLowerCase();
  for (var i = 0; i < headers.length; i++) {
    if (headers[i].name.toLowerCase() === lower) return headers[i].value;
  }
  return '';
}

function dateFromInternal_(ms) {
  return ms ? new Date(parseInt(ms, 10)).toUTCString() : '';
}

function collectAttachments_(part, out) {
  out = out || [];
  if (!part) return out;
  if (part.filename && part.body && part.body.attachmentId) {
    out.push({
      name: part.filename,
      mimeType: part.mimeType,
      size: part.body.size,
      attachmentId: part.body.attachmentId
    });
  }
  (part.parts || []).forEach(function (p) {
    collectAttachments_(p, out);
  });
  return out;
}

function collectBodies_(part, texts, htmls) {
  if (!part) return;
  var isAttachment = !!part.filename;
  if (!isAttachment && part.body && part.body.data) {
    var text = decodePart_(part);
    if (part.mimeType === 'text/plain') texts.push(text);
    else if (part.mimeType === 'text/html') htmls.push(text);
  }
  (part.parts || []).forEach(function (p) {
    collectBodies_(p, texts, htmls);
  });
}

function decodePart_(part) {
  var bytes = toBytes_(part.body.data);
  var charset = 'UTF-8';
  var ct = headerValue_(part, 'Content-Type');
  var m = /charset="?([^";\s]+)"?/i.exec(ct);
  if (m) charset = m[1];
  try {
    return Utilities.newBlob(bytes).getDataAsString(charset);
  } catch (err) {
    return Utilities.newBlob(bytes).getDataAsString('UTF-8');
  }
}

var ENTITIES = {
  nbsp: ' ', amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", ndash: '-', mdash: '-',
  hellip: '...', lsquo: "'", rsquo: "'", ldquo: '"', rdquo: '"', copy: '(c)', reg: '(R)', bull: '*'
};

function htmlToText_(html) {
  var s = html;
  s = s.replace(/<(script|style|head)[^>]*>[\s\S]*?<\/\1>/gi, '');
  s = s.replace(/<!--[\s\S]*?-->/g, '');
  s = s.replace(/<br\s*\/?>/gi, '\n');
  s = s.replace(/<\/(p|div|tr|li|h[1-6]|table|blockquote)>/gi, '\n');
  s = s.replace(/<li[^>]*>/gi, '- ');
  s = s.replace(/<\/t[dh]>/gi, '\t');
  s = s.replace(/<a\s[^>]*href="([^"]*)"[^>]*>([\s\S]*?)<\/a>/gi, function (all, href, label) {
    var plain = label.replace(/<[^>]+>/g, '').trim();
    return plain && plain !== href ? plain + ' (' + href + ')' : href;
  });
  s = s.replace(/<[^>]+>/g, '');
  s = s.replace(/&#(\d+);/g, function (all, n) {
    return String.fromCharCode(parseInt(n, 10));
  });
  s = s.replace(/&#x([0-9a-f]+);/gi, function (all, n) {
    return String.fromCharCode(parseInt(n, 16));
  });
  s = s.replace(/&([a-z]+);/gi, function (all, n) {
    var v = ENTITIES[n.toLowerCase()];
    return v === undefined ? all : v;
  });
  s = s.replace(/[ \t]+\n/g, '\n').replace(/\n{3,}/g, '\n\n');
  return s.trim();
}
