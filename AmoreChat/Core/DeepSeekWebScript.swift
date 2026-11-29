import Foundation

/// Only this script touches the site's own stored login state, inside the official main frame.
/// userToken is the official storage handle: JSON { value: String, __version: "0" } (or legacy String).
/// Verified in public main.b2127178f0.js, modules 91805 / 6594 / 55652; never read password fields.
/// Tokens stay in a JS closure and are attached ONLY to the two exact same-origin API requests.
/// They are never returned by evaluateJavaScript, bridged to Swift, logged, or sent to a backend.
enum DeepSeekWebScript {
    static let cancel = "window.__amoreDeepSeekExport?.abort(); undefined;"

    static func start(operationID: String, channel: String) -> String {
        let config: [String: Any] = ["operation": operationID, "channel": channel,
            "maxBytes": DeepSeekWebImportPolicy.maxArchiveBytes, "chunkBytes": DeepSeekWebImportPolicy.chunkBytes]
        let json = (try? JSONSerialization.data(withJSONObject: config)) ?? Data("{}".utf8)
        let literal = String(decoding: json, as: UTF8.self)
        return #"""
        (() => {
          "use strict";
          const config = \#(literal);
          if (location.origin !== "https://chat.deepseek.com" || window.top !== window) return "blocked";
          window.__amoreDeepSeekExport?.abort();
          const controller = new AbortController();
          window.__amoreDeepSeekExport = controller;
          const fail = code => { throw {amoreCode: code}; };
          const post = (kind, rest = {}) => window.webkit.messageHandlers[config.channel]
            .postMessage({operation: config.operation, kind, ...rest});
          const pause = ms => new Promise((resolve, reject) => {
            if (controller.signal.aborted) return reject({amoreCode: "timeout"});
            const stop = () => { clearTimeout(timer); reject({amoreCode: "timeout"}); };
            const timer = setTimeout(() => { controller.signal.removeEventListener("abort", stop); resolve(); }, ms);
            controller.signal.addEventListener("abort", stop, {once: true});
          });
          const wholeTimeout = setTimeout(() => controller.abort(), 600000);
          (async () => {
            let token;
            try {
              const stored = JSON.parse(localStorage.getItem("userToken") || "null");
              token = typeof stored === "string" ? stored : stored?.value;
            } catch { fail("notLoggedIn"); }
            if (typeof token !== "string" || !token || token.length > 16384) fail("notLoggedIn");
            const headers = {Accept: "application/json", Authorization: "Bearer " + token};
            // The device ID is also kept in this closure, not sent to the native bridge.
            try {
              const device = localStorage.getItem("deepseek-device-id:chat");
              if (/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(device || "")) {
                headers["x-device-id"] = device;
                headers["x-device-model"] = "";
              }
            } catch { /* Let the official API decide whether its device header is required. */ }
            const api = async path => {
              if (!["/api/v0/download_export_history", "/api/v0/export_all"].includes(path)) fail("unsupportedResponse");
              const timer = setTimeout(() => controller.abort(), 30000);
              let reader;
              try {
                const response = await fetch(path, {method: "GET", headers, mode: "same-origin",
                  credentials: "same-origin", redirect: "error", cache: "no-store", referrerPolicy: "no-referrer",
                  signal: controller.signal});
                if (response.status === 401 || response.status === 403) fail("authExpired");
                if (response.status === 429) fail("rateLimited");
                if (!response.ok || !response.body) fail("network");
                reader = response.body.getReader();
                const decoder = new TextDecoder();
                let length = 0, text = "";
                for (;;) {
                  const part = await reader.read();
                  if (part.done) break;
                  length += part.value.byteLength;
                  if (length > 65536) fail("unsupportedResponse");
                  text += decoder.decode(part.value, {stream: true});
                }
                text += decoder.decode();
                let value;
                try { value = JSON.parse(text); } catch { fail("unsupportedResponse"); }
                if (!value || value.code !== 0 || !value.data || !Number.isInteger(value.data.biz_code)) fail("exportFailed");
                return value.data;
              } finally {
                clearTimeout(timer);
                if (reader) { try { await reader.cancel(); } catch {} }
              }
            };
            const state = async () => {
              const data = await api("/api/v0/download_export_history");
              if (data.biz_code === 1 || data.biz_code === 2) return {status: "EMPTY"};
              if (data.biz_code !== 0 || !data.biz_data) fail("unsupportedResponse");
              const value = data.biz_data;
              if (["INIT", "CREATED", "PENDING"].includes(value.status)) return {status: "PENDING"};
              if (value.status === "FAILED") fail("exportFailed");
              if (value.status !== "FINISHED" || typeof value.history_download_url !== "string"
                  || value.history_download_url.length > 8192) fail("unsupportedResponse");
              return {status: "FINISHED", url: value.history_download_url};
            };
            await post("state", {value: "starting"});
            let current = await state();
            if (current.status === "EMPTY") {
              const created = await api("/api/v0/export_all");
              if (created.biz_code === 1) fail("rateLimited");
              if (created.biz_code !== 0) fail("exportFailed");
              current = {status: "PENDING"};
            }
            for (let polls = 0; current.status !== "FINISHED"; ++polls) {
              if (polls >= 120 || controller.signal.aborted) fail("timeout");
              await post("state", {value: "pending"});
              await pause(5000);
              current = await state();
              // A missing/expired task after creation must not cause repeated export requests.
              if (current.status === "EMPTY") fail("exportFailed");
            }
            token = undefined;
            delete headers.Authorization;
            delete headers["x-device-id"];
            delete headers["x-device-model"];
        """# + download + #"""
          })().catch(async error => {
            const codes = ["notLoggedIn", "authExpired", "rateLimited", "exportFailed", "timeout",
              "unsupportedResponse", "downloadHost", "downloadUnavailable", "archiveTooLarge", "network"];
            const code = codes.includes(error?.amoreCode) ? error.amoreCode : controller.signal.aborted ? "timeout" : "network";
            try { await post("error", {code}); } catch {}
          }).finally(() => {
            clearTimeout(wholeTimeout);
            if (window.__amoreDeepSeekExport === controller) delete window.__amoreDeepSeekExport;
          });
          return "started";
        })();
        """#
    }

    private static let download = #"""
            let url;
            try { url = new URL(current.url, location.origin); } catch { fail("downloadHost"); }
            const host = url.hostname.toLowerCase();
            if (url.protocol !== "https:" || url.username || url.password || (url.port && url.port !== "443")
                || host.endsWith(".") || !(host === "deepseek.com" || host.endsWith(".deepseek.com"))) fail("downloadHost");
            await post("state", {value: "downloading"});
            // Do not copy Authorization, cookies, device IDs, or referrer to a signed download URL.
            // Do not follow redirects; native code never sees the signed URL, either.
            const timer = setTimeout(() => controller.abort(), 120000);
            let reader;
            try {
              let response;
              try {
                response = await fetch(url.href, {method: "GET", mode: "cors", credentials: "omit",
                  redirect: "error", cache: "no-store", referrerPolicy: "no-referrer", signal: controller.signal});
              } catch { fail(controller.signal.aborted ? "timeout" : "downloadUnavailable"); }
              if (!response.ok || !response.body) fail("downloadUnavailable");
              const type = (response.headers.get("Content-Type") || "").split(";")[0].trim().toLowerCase();
              if (type && !["application/zip", "application/x-zip-compressed", "application/octet-stream",
                  "binary/octet-stream"].includes(type)) fail("downloadUnavailable");
              const rawLength = response.headers.get("Content-Length");
              let expected = null;
              if (rawLength !== null) {
                if (!/^\d+$/.test(rawLength)) fail("downloadUnavailable");
                expected = Number(rawLength);
                if (!Number.isSafeInteger(expected) || expected > config.maxBytes) fail("archiveTooLarge");
                if (expected < 22) fail("downloadUnavailable");
              }
              reader = response.body.getReader();
              await post("begin", {size: expected});
              let count = 0, sequence = 0, used = 0;
              const buffer = new Uint8Array(config.chunkBytes);
              const flush = async () => {
                if (!used) return;
                let binary = "";
                for (let at = 0; at < used; at += 8192) {
                  binary += String.fromCharCode(...buffer.subarray(at, Math.min(at + 8192, used)));
                }
                // Reply is awaited before the next chunk; no unbounded postMessage queue.
                const ack = await post("chunk", {sequence: sequence++, data: btoa(binary)});
                if (ack !== "ok") fail("downloadUnavailable");
                used = 0;
              };
              for (;;) {
                const part = await reader.read();
                if (part.done) break;
                if (!(part.value instanceof Uint8Array)) fail("downloadUnavailable");
                count += part.value.byteLength;
                if (count > config.maxBytes || (expected !== null && count > expected)) fail("archiveTooLarge");
                for (let at = 0; at < part.value.length;) {
                  const take = Math.min(buffer.length - used, part.value.length - at);
                  buffer.set(part.value.subarray(at, at + take), used);
                  used += take; at += take;
                  if (used === buffer.length) await flush();
                }
              }
              if (count < 22 || (expected !== null && count !== expected)) fail("downloadUnavailable");
              await flush();
              await post("finish");
            } finally {
              clearTimeout(timer);
              if (reader) { try { await reader.cancel(); } catch {} }
            }
    """#
}
