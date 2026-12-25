package hiker;

import org.mozilla.javascript.BaseFunction;
import org.mozilla.javascript.Context;
import org.mozilla.javascript.Scriptable;
import org.mozilla.javascript.ScriptableObject;

import com.google.gson.Gson;
import com.google.gson.JsonObject;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;

/**
 * C2/C3: Hiker 规则 JS 运行时上下文。
 *
 * 负责注入海阔全局变量（MY_RULE/MY_URL/MY_HOME/MY_TYPE/MY_PARAMS/MY_PAGE/MY_KEYWORD/
 * MY_CLASS_NAME/MY_CLASS_URL/MY_NAME/MY_TICKET/MOBILE_UA/PC_UA/input/CALLBACK_KEY），
 * 注册结果 API（setResult/setHomeResult/setSearchResult/setStrResult/setLastChapterResult/
 * setPreResult/setError/getResCode/getUrl/getParam/getRule/log/toast/back/refresh），
 * 并通过 HikerSandbox 在严格白名单下执行。
 */
public class HikerRuntime {
    private static final Gson GSON = new Gson();

    public static final String MOBILE_UA =
        "Mozilla/5.0 (Linux; Android 11; Mi 10 Pro) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/88.0.4324.152 Mobile Safari/537.36";
    public static final String PC_UA =
        "Mozilla/5.0 (Windows NT 10.0; WOW64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/49.0.2623.87 Safari/537.36";

    /** 规范 §6.3：MY_TICKET(UUID) ↔ 规则标题映射，供隐藏注入键 ruleTitleKey 反查存储命名空间 */
    private static final Map<String, String> TICKET_TITLE = new ConcurrentHashMap<String, String>();

    public static String ticketFor(String title) {
        String t = title == null ? "" : title;
        return UUID.nameUUIDFromBytes(t.getBytes(StandardCharsets.UTF_8)).toString();
    }

    public static String titleForTicket(String ticket) {
        return ticket == null ? null : TICKET_TITLE.get(ticket);
    }

    /** JS 侧 API 包装层：与海阔一致，callbackKey/ruleKey/typeKey 强制取全局值，urlKey 缺省取 MY_URL */
    private static final String PRELUDE =
        "function setResult(o, callbackKey, ruleKey, typeKey) {\n" +
        "  callbackKey = CALLBACK_KEY; ruleKey = MY_RULE; typeKey = MY_TYPE;\n" +
        "  __hiker('setResult', o, callbackKey, ruleKey, typeKey);\n" +
        "}\n" +
        "function setHomeResult(o, callbackKey, ruleKey, typeKey) {\n" +
        "  callbackKey = CALLBACK_KEY; ruleKey = MY_RULE; typeKey = MY_TYPE;\n" +
        "  __hiker('setHomeResult', o, callbackKey, ruleKey, typeKey);\n" +
        "}\n" +
        "function setSearchResult(o, callbackKey, ruleKey, typeKey) {\n" +
        "  callbackKey = CALLBACK_KEY; ruleKey = MY_RULE; typeKey = MY_TYPE;\n" +
        "  __hiker('setSearchResult', o, callbackKey, ruleKey, typeKey);\n" +
        "}\n" +
        "function setStrResult(o, callbackKey, ruleKey) {\n" +
        "  callbackKey = CALLBACK_KEY; ruleKey = MY_RULE;\n" +
        "  __hiker('setStrResult', o, callbackKey, ruleKey);\n" +
        "}\n" +
        "function setLastChapterResult(o, callbackKey, ruleKey) {\n" +
        "  callbackKey = CALLBACK_KEY; ruleKey = MY_RULE;\n" +
        "  __hiker('setLastChapterResult', o, callbackKey, ruleKey);\n" +
        "}\n" +
        "function setPreResult(o, callbackKey, ruleKey) {\n" +
        "  callbackKey = CALLBACK_KEY; ruleKey = MY_RULE;\n" +
        "  __hiker('setPreResult', o, callbackKey, ruleKey);\n" +
        "}\n" +
        "function setError(o, callbackKey, ruleKey) {\n" +
        "  callbackKey = CALLBACK_KEY; ruleKey = MY_RULE;\n" +
        "  __hiker('setError', o, callbackKey, ruleKey);\n" +
        "}\n" +
        "var error = setError;\n" +
        "function getResCode(callbackKey) {\n" +
        "  callbackKey = CALLBACK_KEY;\n" +
        "  return __hiker('getResCode', callbackKey);\n" +
        "}\n" +
        "var getCode = getResCode;\n" +
        "function getUrl(urlKey) {\n" +
        "  urlKey = urlKey || MY_URL;\n" +
        "  return __hiker('getUrl', urlKey);\n" +
        "}\n" +
        "function getParam(key, defaultValue, urlKey) {\n" +
        "  urlKey = urlKey || MY_URL;\n" +
        "  return __hiker('getParam', key, defaultValue, urlKey);\n" +
        "}\n" +
        "function getRule(ruleStrKey) {\n" +
        "  ruleStrKey = JSON.stringify(MY_RULE);\n" +
        "  return __hiker('getRule', ruleStrKey);\n" +
        "}\n" +
        "function getHome(url, urlKey) {\n" +
        "  urlKey = urlKey || MY_URL;\n" +
        "  return __hiker('getHome', url, urlKey);\n" +
        "}\n" +
        "function pd(h, r, base) {\n" +
        "  return __hiker('pd', h, r, base || MY_URL);\n" +
        "}\n" +
        "function pdfh(h, r) {\n" +
        "  return __hiker('pdfh', h, r);\n" +
        "}\n" +
        "function pdfa(h, r) {\n" +
        "  return __hiker('pdfa', h, r);\n" +
        "}\n" +
        "function pdfla(h, r, base) {\n" +
        "  return __hiker('pdfla', h, r, base || MY_URL);\n" +
        "}\n" +
        "function joinUrl(base, child) {\n" +
        "  return __hiker('joinUrl', base, child);\n" +
        "}\n" +
        "var defaultParser = {pd: pd, pdfh: pdfh, pdfa: pdfa, pdfla: pdfla};\n" +
        "function log(o, ruleKey) {\n" +
        "  ruleKey = MY_RULE;\n" +
        "  __hiker('log', o, ruleKey);\n" +
        "}\n" +
        "function toast(str) {\n" +
        "  __hiker('toast', str);\n" +
        "}\n" +
        "function back(refreshPage) {\n" +
        "  __hiker('back', refreshPage);\n" +
        "}\n" +
        "function refresh(scrollTop) {\n" +
        "  __hiker('refresh', scrollTop);\n" +
        "}\n" +
        "function fetch(url, options, ruleKey) {\n" +
        "  ruleKey = MY_RULE;\n" +
        "  return __hiker('fetch', url, options, ruleKey);\n" +
        "}\n" +
        "function request(url, options, ruleKey) {\n" +
        "  ruleKey = MY_RULE;\n" +
        "  return __hiker('request', url, options, ruleKey);\n" +
        "}\n" +
        "function post(url, options, ruleKey) {\n" +
        "  ruleKey = MY_RULE;\n" +
        "  return __hiker('post', url, options, ruleKey);\n" +
        "}\n" +
        "function postRequest(url, options, ruleKey) {\n" +
        "  ruleKey = MY_RULE;\n" +
        "  return __hiker('postRequest', url, options, ruleKey);\n" +
        "}\n" +
        "function fetchCookie(url, options, ruleKey) {\n" +
        "  ruleKey = MY_RULE;\n" +
        "  return __hiker('fetchCookie', url, options, ruleKey);\n" +
        "}\n" +
        "function getCookie(url) {\n" +
        "  return __hiker('getCookie', url);\n" +
        "}\n" +
        "function batchFetch(params, threadNum, ruleKey) {\n" +
        "  ruleKey = MY_RULE;\n" +
        "  return JSON.parse(__hiker('batchFetch', params, threadNum, ruleKey));\n" +
        "}\n" +
        "var bf = batchFetch;\n" +
        // ---- C7: 存储与虚拟文件 ----
        "function getVar(o, defaultVal) {\n" +
        "  return __hiker('getVar', o, defaultVal);\n" +
        "}\n" +
        "function putVar(o, o2) {\n" +
        "  __hiker('putVar', o, o2);\n" +
        "}\n" +
        "function clearVar(o) {\n" +
        "  __hiker('clearVar', o);\n" +
        "}\n" +
        "function getMyVar(o, defaultVal, ruleTitleKey) {\n" +
        "  ruleTitleKey = MY_TICKET;\n" +
        "  return __hiker('getMyVar', o, defaultVal, ruleTitleKey);\n" +
        "}\n" +
        "function putMyVar(o, o2, ruleTitleKey) {\n" +
        "  ruleTitleKey = MY_TICKET;\n" +
        "  __hiker('putMyVar', o, o2, ruleTitleKey);\n" +
        "}\n" +
        "function clearMyVar(o, ruleTitleKey) {\n" +
        "  ruleTitleKey = MY_TICKET;\n" +
        "  __hiker('clearMyVar', o, ruleTitleKey);\n" +
        "}\n" +
        "function getItem(key, def, ruleTitleKey) {\n" +
        "  ruleTitleKey = MY_TICKET;\n" +
        "  return __hiker('getItem', key, def, ruleTitleKey);\n" +
        "}\n" +
        "function setItem(key, v, ruleTitleKey) {\n" +
        "  ruleTitleKey = MY_TICKET;\n" +
        "  __hiker('setItem', key, v, ruleTitleKey);\n" +
        "}\n" +
        "function clearItem(key, ruleTitleKey) {\n" +
        "  ruleTitleKey = MY_TICKET;\n" +
        "  __hiker('clearItem', key, ruleTitleKey);\n" +
        "}\n" +
        "function fileExist(path, ruleTitleKey) {\n" +
        "  ruleTitleKey = MY_TICKET;\n" +
        "  return __hiker('fileExist', path, ruleTitleKey) + '' == 'true';\n" +
        "}\n" +
        "var exist = fileExist;\n" +
        "function readFile(filePath, ruleTitleKey) {\n" +
        "  ruleTitleKey = MY_TICKET;\n" +
        "  return __hiker('readFile', filePath, ruleTitleKey);\n" +
        "}\n" +
        "function writeFile(filePath, content) {\n" +
        "  __hiker('writeFile', filePath, content);\n" +
        "}\n" +
        "function saveFile(filePath, content, ruleTitleKey) {\n" +
        "  ruleTitleKey = MY_TICKET;\n" +
        "  __hiker('saveFile', filePath, content, ruleTitleKey);\n" +
        "}\n" +
        "function deleteFile(filePath, ruleTitleKey) {\n" +
        "  ruleTitleKey = MY_TICKET;\n" +
        "  __hiker('deleteFile', filePath, ruleTitleKey);\n" +
        "}\n" +
        "function getPath(filePath) {\n" +
        "  return __hiker('getPath', filePath);\n" +
        "}\n" +
        "function writeHexFile(filePath, hex) {\n" +
        "  __hiker('writeHexFile', filePath, hex);\n" +
        "}\n" +
        // ---- C8: 加密/编码 ----
        "function base64Encode(o1) {\n" +
        "  return __hiker('base64Encode', o1);\n" +
        "}\n" +
        "function base64Decode(o1) {\n" +
        "  return __hiker('base64Decode', o1);\n" +
        "}\n" +
        "function encodeStr(o1, o2) {\n" +
        "  return __hiker('encodeStr', o1, o2);\n" +
        "}\n" +
        "function decodeStr(o1, o2) {\n" +
        "  return __hiker('decodeStr', o1, o2);\n" +
        "}\n" +
        "function aesEncode(o1, o2) {\n" +
        "  return __hiker('aesEncode', o1, o2);\n" +
        "}\n" +
        "function aesDecode(o1, o2) {\n" +
        "  return __hiker('aesDecode', o1, o2);\n" +
        "}\n" +
        "function rsaEncrypt(data, key, options) {\n" +
        "  return __hiker('rsaEncrypt', data, key, options);\n" +
        "}\n" +
        "function rsaDecrypt(data, key, options) {\n" +
        "  return __hiker('rsaDecrypt', data, key, options);\n" +
        "}\n" +
        "function md5(c) {\n" +
        "  return __hiker('md5', c);\n" +
        "}\n" +
        "function getCryptoJS() {\n" +
        "  return __hiker('getCryptoJS');\n" +
        "}\n" +
        "function getPrivateJS(c) {\n" +
        "  return __hiker('getPrivateJS', c);\n" +
        "}\n" +
        "var __globalEval = eval;\n" +
        "function evalPrivateJS(c) {\n" +
        "  return __globalEval(__hiker('evalPrivateJS', c));\n" +
        "}\n" +
        "var rc4 = {\n" +
        "  encode: function(data, key, charset) { return __hiker('rc4Encode', data, key, charset); },\n" +
        "  decode: function(data, key, charset) { return __hiker('rc4Decode', data, key, charset); }\n" +
        "};\n" +
        "var _base64 = {\n" +
        "  DEFAULT: 0, NO_PADDING: 1, NO_WRAP: 2, CRLF: 4, URL_SAFE: 8,\n" +
        "  encodeToString: function(input, flags) { return __hiker('base64EncodeBytes', input); },\n" +
        "  decode: function(str, flags) { return JSON.parse(__hiker('base64DecodeBytes', str)); },\n" +
        "  decodeToString: function(str, flags) { return __hiker('base64DecodeString', str); }\n" +
        "};\n" +
        "function hexToBytes(c) {\n" +
        "  var hexString = String(c == null ? '' : c);\n" +
        "  var MAP_HEX = {'0':0,'1':1,'2':2,'3':3,'4':4,'5':5,'6':6,'7':7,'8':8,'9':9," +
        "'a':10,'b':11,'c':12,'d':13,'e':14,'f':15,'A':10,'B':11,'C':12,'D':13,'E':14,'F':15};\n" +
        "  var bytes = new Uint8Array(Math.floor(hexString.length / 2));\n" +
        "  var i;\n" +
        "  for (i = 0; i < bytes.length; i++) {\n" +
        "    var a = MAP_HEX[hexString[i * 2]];\n" +
        "    var b = MAP_HEX[hexString[i * 2 + 1]];\n" +
        "    if (a === undefined || b === undefined) break;\n" +
        "    bytes[i] = (a << 4) | b;\n" +
        "  }\n" +
        "  return i === bytes.length ? bytes : bytes.slice(0, i);\n" +
        "}\n" +
        // ---- C9: 公共存储 / 页面 UI 与生命周期（无 UI 宿主时安全降级） ----
        "function setPublicItem(k, v) {\n" +
        "  __hiker('setPublicItem', k, v);\n" +
        "}\n" +
        "function getPublicItem(k, def) {\n" +
        "  return __hiker('getPublicItem', k, def);\n" +
        "}\n" +
        "function clearPublicItem(k) {\n" +
        "  __hiker('clearPublicItem', k);\n" +
        "}\n" +
        "function refreshPage() { __hiker('refreshPage'); }\n" +
        "function setPageTitle(t) { __hiker('setPageTitle', t); }\n" +
        "function setPagePicUrl(u) { __hiker('setPagePicUrl', u); }\n" +
        "function setTextColor(c) { __hiker('setTextColor', c); }\n" +
        "function updateItem(id, o) { __hiker('updateItem', id, o); }\n" +
        "function deleteItem(id) { __hiker('deleteItem', id); }\n" +
        "function deleteItemByCls(c) { __hiker('deleteItemByCls', c); }\n" +
        "function addItemBefore(id, items) { __hiker('addItemBefore', id, items); }\n" +
        "function addItemAfter(id, items) { __hiker('addItemAfter', id, items); }\n" +
        "function addItem(items) { __hiker('addItem', items); }\n" +
        "function addItems(items) { __hiker('addItems', items); }\n" +
        "function findItem(id) { return __hiker('findItem', id); }\n" +
        "var _findItem = findItem;\n" +
        "function findItemsByCls(c) { return __hiker('findItemsByCls', c); }\n" +
        "var _findItemsByCls = findItemsByCls;\n" +
        "function addListener(e, js) { __hiker('addListener', e, js); }\n" +
        "var listen = addListener;\n" +
        "function removeListener(e) { __hiker('removeListener', e); }\n" +
        "function showLoading(t) { __hiker('showLoading', t); }\n" +
        "function hideLoading() { __hiker('hideLoading'); }\n" +
        "function confirm(o) { __hiker('confirm', o); }\n" +
        "function showSelectOptions(o) { __hiker('showSelectOptions', o); }\n" +
        "function getAppVersion() { return __hiker('getAppVersion'); }\n" +
        "function openWeb(u) { __hiker('openWeb', u); }\n" +
        "function copy(t) { __hiker('copy', t); }\n" +
        // 手册 §04/§06 常用别名与增强（与海阔小程序 JS 环境对齐）
        "var parseDom = pd;\n" +
        "var parseDomForHtml = pdfh;\n" +
        "var parseDomForArray = pdfa;\n" +
        "function __withPcUa(options) {\n" +
        "  var o = {};\n" +
        "  if (options && typeof options === 'object') { for (var k in options) o[k] = options[k]; }\n" +
        "  if (!o.headers) o.headers = {};\n" +
        "  if (!o.headers['User-Agent'] && !o.headers['user-agent']) o.headers['User-Agent'] = PC_UA;\n" +
        "  return o;\n" +
        "}\n" +
        "function fetchPC(url, options, ruleKey) { return fetch(url, __withPcUa(options), ruleKey); }\n" +
        "function postPC(url, options, ruleKey) { return post(url, __withPcUa(options), ruleKey); }\n" +
        "function buildUrl(base, params) {\n" +
        "  var b = String(base == null ? '' : base);\n" +
        "  if (!params || typeof params !== 'object') return b;\n" +
        "  var q = [];\n" +
        "  for (var k in params) {\n" +
        "    if (params[k] === undefined || params[k] === null) continue;\n" +
        "    q.push(encodeURIComponent(k) + '=' + encodeURIComponent(String(params[k])));\n" +
        "  }\n" +
        "  if (!q.length) return b;\n" +
        "  return b + (b.indexOf('?') < 0 ? '?' : '&') + q.join('&');\n" +
        "}\n" +
        "function listMyVarKeys(ruleTitleKey) {\n" +
        "  ruleTitleKey = MY_TICKET;\n" +
        "  var s = __hiker('listMyVarKeys', ruleTitleKey);\n" +
        "  return s ? JSON.parse(s) : [];\n" +
        "}\n" +
        "function parseLazyRule(url) { return __hiker('parseLazyRule', url); }\n" +
        "function isVideoOrMusic(url) { return __hiker('isVideoOrMusic', url) + '' == 'true'; }\n" +
        "function getUa() { return __hiker('getUa'); }\n" +
        "function clearM3u8Ad(url, options, rules) { return __hiker('clearM3u8Ad', url, options, rules); }\n" +
        "function fixM3u8(url, text) { return __hiker('fixM3u8', url, text); }\n" +
        // 手册 §56/§57：同步沙箱内以串行确定性执行替代多线程，语义兼容单任务/进度监听与 break
        "function batchExecute(tasks, listener, successCount) {\n" +
        "  var arr = Array.isArray(tasks) ? tasks : [];\n" +
        "  var ok = 0, limit = successCount > 0 ? successCount : arr.length;\n" +
        "  for (var i = 0; i < arr.length && ok < limit; i++) {\n" +
        "    var t = arr[i], ret, err = '';\n" +
        "    try { ret = typeof t.func === 'function' ? t.func(t.param, t.id) : undefined; ok++; }\n" +
        "    catch (e) { err = String(e && e.message ? e.message : e); }\n" +
        "    if (listener && typeof listener.func === 'function') {\n" +
        "      var br = listener.func(listener.param, t.id, err, ret);\n" +
        "      if (br === 'break') break;\n" +
        "    }\n" +
        "  }\n" +
        "  return ok;\n" +
        "}\n" +
        "var be = batchExecute;\n" +
        "function syncExecute(task) { return batchExecute([task], null, 1); }\n";

    /** 手册 §01-§86 全量 JS API 外观（UI/系统能力按 D3 沙箱安全降级） */
    private static final String HANDBOOK_EXT =
        "var error = setError, bf = batchFetch, closeMe = function() {};\n" +
        "function registerDNS(o) { __hiker('registerDNS', o); }\n" +
        "function ipping(ip, t) { return __hiker('ipping', ip, t) + '' == 'true'; }\n" +
        "function findReachableIP(ips, t) { return __hiker('findReachableIP', ips, t); }\n" +
        "function getColTypes() { return JSON.parse(__hiker('getColTypes')); }\n" +
        "function getLastRules(n) { return JSON.parse(__hiker('getLastRules', n)); }\n" +
        "function getRuleCount() { return __hiker('getRuleCount'); }\n" +
        "function getHomeSub() { return JSON.parse(__hiker('getHomeSub')); }\n" +
        "function hasHomeSub(u) { return __hiker('hasHomeSub', u) + '' == 'true'; }\n" +
        "function getPastes() { return JSON.parse(__hiker('getPastes')); }\n" +
        "function sharePaste(c, p) { return __hiker('sharePaste', c, p); }\n" +
        "function getCookie(u) { return __hiker('getCookie', u); }\n" +
        "function getHeaderUrl(u) { return __hiker('getHeaderUrl', u); }\n" +
        "function getRequestHeaders(u) { return JSON.parse(__hiker('getRequestHeaders', u)); }\n" +
        "function buildWebDav(url, user, password) {\n" +
        "  var u = url, us = user || '', pw = password || '';\n" +
        "  function child(name) { return u + (u.charAt(u.length - 1) === '/' ? '' : '/') + encodeURIComponent(name); }\n" +
        "  return { url: u,\n" +
        "    list: function() { return JSON.parse(__hiker('webdav', 'list', u, us, pw, '')); },\n" +
        "    download: function(n, t) { return __hiker('webdav', 'download', child(n), us, pw, t); },\n" +
        "    upload: function(n, s) { return __hiker('webdav', 'upload', child(n), us, pw, s); },\n" +
        "    delete: function(n) { return __hiker('webdav', 'delete', child(n), us, pw, ''); },\n" +
        "    makeDir: function(n) { return __hiker('webdav', 'makeDir', child(n), us, pw, ''); }\n" +
        "  };\n" +
        "}\n" +
        "function getEpubChapters(path) { return JSON.parse(__hiker('getEpubChapters', path)); }\n" +
        "function getEpubContent(path, chapterUrl) { return __hiker('getEpubContent', path, chapterUrl); }\n" +
        "function getEpubMetadata(path) { return JSON.parse(__hiker('getEpubMetadata', path)); }\n" +
        "function initChaquopy(path) { return __hiker('initChaquopy', path); }\n" +
        "function request00(u, o) { return request(u, o); }\n" +
        "function requestAsync(u, o, k, cb) {\n" +
        "  var r = request(u, o);\n" +
        "  if (typeof k === 'function') { cb = k; k = u; }\n" +
        "  if (typeof cb === 'function') cb(k, r);\n" +
        "}\n" +
        "function parsePaste(u) { return __hiker('parsePaste', u); }\n" +
        "function saveImage(urls, path) { return __hiker('saveImage', urls, path); }\n" +
        "function getPageTitle() { return __hiker('getPageTitle'); }\n" +
        "function setPageParams(o) { __hiker('setPageParams', o); }\n" +
        "function setLastChapterRule(r) { __hiker('setLastChapterRule', r); }\n" +
        "function backToHome() { __hiker('backToHome'); }\n" +
        "function refreshX5WebView(u) { __hiker('refreshX5WebView', u); }\n" +
        "function refreshX5Desc(r) { __hiker('refreshX5Desc', r); }\n" +
        "function downloadFile(u, t, h) { return __hiker('downloadFile', u, t, h); }\n" +
        "function requireDownload(u, t, h) { return __hiker('requireDownload', u, t, h); }\n" +
        "function cacheM3u8(u, o, n) { return __hiker('cacheM3u8', u, o, n); }\n" +
        "function batchCacheM3u8(a) { return JSON.parse(__hiker('batchCacheM3u8', a)); }\n" +
        "var bcm = batchCacheM3u8;\n" +
        "function cacheM3u8WithPngProxy(u, o, n) { return __hiker('cacheM3u8WithPngProxy', u, o, n); }\n" +
        "function convertM3u8WithPngProxy(c, o) { return __hiker('convertM3u8WithPngProxy', c, o); }\n" +
        "function clearM3u8AdLazy(u, o, rules) { return __hiker('clearM3u8AdLazy', u, o, rules); }\n" +
        "function getIP() { return __hiker('getIP'); }\n" +
        "function hexToBase64(hex) { return __hiker('hexToBase64', hex); }\n" +
        "function hexToBytes(hex) {\n" +
        "  var a = JSON.parse(__hiker('hexToBytes', hex));\n" +
        "  return typeof Uint8Array === 'function' ? new Uint8Array(a) : a;\n" +
        "}\n" +
        "function convertBase64Image(u) { return __hiker('convertBase64Image', u); }\n" +
        "function xpath(item, expr, type) { return __hiker('xpath', item, expr, type); }\n" +
        "function xpathArray(item, expr) { return JSON.parse(__hiker('xpathArray', item, expr)); }\n" +
        "var xpa = xpathArray;\n" +
        "function searchContains(text, key, ignoreCase) { return __hiker('searchContains', text, key, ignoreCase) + '' == 'true'; }\n" +
        "function getSearchMode() { return Number(__hiker('getSearchMode')); }\n" +
        "function setSearchMode(mode) { __hiker('setSearchMode', mode); }\n" +
        "function setPageReverse(b) { __hiker('setPageReverse', b); }\n" +
        "function isPageReversed() { return __hiker('isPageReversed') + '' == 'true'; }\n" +
        "var config = {};\n" +
        "function initConfig(o) { config = o || {}; __hiker('initConfig', config); return config; }\n" +
        "function requireCache(url, hours, version) {\n" +
        "  var key = '__hiker_rc_' + md5(String(url) + '|' + (version || ''));\n" +
        "  var cached = getItem(key, ''), ts = Number(getItem(key + '_t', '0'));\n" +
        "  if (cached && (!hours || Date.now() - ts < Number(hours) * 3600000)) return __globalEval(cached);\n" +
        "  var code = String(url).indexOf('http://') === 0 || String(url).indexOf('https://') === 0\n" +
        "    ? fetch(String(url), options || {}) : readFile(String(url));\n" +
        "  if (code) { setItem(key, String(code)); setItem(key + '_t', String(Date.now())); return __globalEval(String(code)); }\n" +
        "  return undefined;\n" +
        "}\n" +
        "var rc = requireCache;\n" +
        "function fetchCache(url, hours, version, options) {\n" +
        "  var key = '__hiker_fc_' + md5(String(url) + '|' + (version || ''));\n" +
        "  var cached = getItem(key, ''), ts = Number(getItem(key + '_t', '0'));\n" +
        "  if (cached && (!hours || Date.now() - ts < Number(hours) * 3600000)) return cached;\n" +
        "  var code = fetch(String(url), options || {});\n" +
        "  if (code) { setItem(key, String(code)); setItem(key + '_t', String(Date.now())); }\n" +
        "  return code;\n" +
        "}\n" +
        "var fc = fetchCache;\n" +
        "function deleteCache(url) {\n" +
        "  if (url) {\n" +
        "    var k = md5(String(url) + '|');\n" +
        "    clearItem('__hiker_rc_' + k); clearItem('__hiker_rc_' + k + '_t');\n" +
        "    clearItem('__hiker_fc_' + k); clearItem('__hiker_fc_' + k + '_t');\n" +
        "  } else {\n" +
        "    var keys = listMyVarKeys();\n" +
        "    for (var i = 0; i < keys.length; i++) {\n" +
        "      if (keys[i].indexOf('__hiker_rc_') === 0 || keys[i].indexOf('__hiker_fc_') === 0) clearItem(keys[i]);\n" +
        "    }\n" +
        "  }\n" +
        "}\n" +
        "var requirejs = (function() {\n" +
        "  var cache = {};\n" +
        "  return function(name, options) {\n" +
        "    var key = String(name == null ? '' : name);\n" +
        "    if (cache[key]) return cache[key];\n" +
        "    var code;\n" +
        "    if (key.indexOf('http://') === 0 || key.indexOf('https://') === 0) code = __hiker('requireRemote', key, options);\n" +
        "    else code = readFile('hiker://files/libs/' + key + (key.indexOf('.js') >= 0 ? '' : '.js'));\n" +
        "    if (!code) return {};\n" +
        "    var mod = { exports: {} };\n" +
        "    cache[key] = mod.exports;\n" +
        "    try { new Function('module', 'exports', 'require', String(code))(mod, mod.exports, requirejs); }\n" +
        "    catch (e) { setError(e); }\n" +
        "    cache[key] = mod.exports;\n" +
        "    return mod.exports;\n" +
        "  };\n" +
        "})();\n" +
        "var window0 = { btoa: function(s) { return base64Encode(s); }, atob: function(s) { return base64Decode(s); } };\n" +
        "function __httpReq(kind, url, options) {\n" +
        "  var o = options || {}, hs = null, okcb = null, errcb = null;\n" +
        "  var chain = {\n" +
        "    headers: function(h) { hs = h; return chain; },\n" +
        "    success: function(cb) { okcb = cb; return chain; },\n" +
        "    error: function(cb) { errcb = cb; return chain; },\n" +
        "    start: function() {\n" +
        "      if (hs) { if (!o.headers) o.headers = {}; for (var k in hs) o.headers[k] = hs[k]; }\n" +
        "      var r = kind === 'post' ? post(url, o) : (kind === 'request' ? request(url, o) : fetch(url, o));\n" +
        "      var data = r;\n" +
        "      if (typeof r === 'string' && r) { try { data = JSON.parse(r); } catch (e) { data = r; } }\n" +
        "      if (okcb) okcb(data);\n" +
        "      return { fetch: function(u2, o2) { return __httpReq('fetch', u2, o2); }, start: function() { return chain.start(); } };\n" +
        "    }\n" +
        "  };\n" +
        "  chain.fetch = function(u2, o2) { return __httpReq('fetch', u2, o2); };\n" +
        "  return chain;\n" +
        "}\n" +
        "var http = {\n" +
        "  fetch: function(u, o) { return __httpReq('fetch', u, o); },\n" +
        "  post: function(u, o) { return __httpReq('post', u, o); },\n" +
        "  request: function(u, o) { return __httpReq('request', u, o); }\n" +
        "};\n" +
        "function fetchCodeByWebView(u, o) { return __hiker('fetchCodeByWebView', u, o); }\n" +
        "function executeWebRule(u, js, o) { return __hiker('executeWebRule', u, js, o); }\n" +
        "function refreshVideoUrl(u, restart) { __hiker('refreshVideoUrl', u, restart); }\n" +
        "function publishRule(r) { __hiker('publishRule', r); }\n" +
        "function openAppIntent(pkg, cls, extra) { __hiker('openAppIntent', pkg, cls, extra); }\n" +
        "function createQRCode(text, showInput) { __hiker('createQRCode', text, showInput); }\n" +
        "function createQRCodeToFile(text) { return __hiker('createQRCodeToFile', text); }\n" +
        "function startQRScanPage() { __hiker('startQRScanPage'); }\n" +
        "function shareDirectory(path, name) { __hiker('shareDirectory', path, name); }\n" +
        "function registerTask(id, time, js) { __hiker('registerTask', id, time, js); return id || 'hiker_task'; }\n" +
        "function unRegisterTask(id) { __hiker('unRegisterTask', id); }\n" +
        "function getCpuAbi() { return __hiker('getCpuAbi'); }\n" +
        "function startProxyServer(js) { return __hiker('startProxyServer', js); }\n" +
        "function getReadContentData(url, options) {\n" +
        "  var u = url || MY_URL;\n" +
        "  var body = executeWebRule(u, \"document.body ? document.body.innerText : ''\", options) || '';\n" +
        "  return { content: String(body), nextUrl: '' };\n" +
        "}\n" +
        "function loadReadContentPage(url, options) {\n" +
        "  var d = [], data = getReadContentData(url, options);\n" +
        "  var lines = String(data.content || '').split(/\\r?\\n/);\n" +
        "  for (var i = 0; i < lines.length; i++) {\n" +
        "    var t = lines[i].trim();\n" +
        "    if (t) d.push({ title: t, url: 'hiker://empty', col_type: 'long_text' });\n" +
        "  }\n" +
        "  setResult(d);\n" +
        "  return d;\n" +
        "}\n";

    /** C9: $.require / $.exports / storage0（在 Hikerurl.js 插件之后注入） */
    private static final String PLUGIN_EXT =
        "$.exports = {};\n" +
        "$.importParam = undefined;\n" +
        "$.__cache = {};\n" +
        "$.require = function(path, importParam) {\n" +
        "  var key = String(path == null ? '' : path);\n" +
        "  var cacheKey = key.indexOf('://') < 0 ? 'hiker://page/' + key : key;\n" +
        "  if (Object.prototype.hasOwnProperty.call($.__cache, cacheKey)) return $.__cache[cacheKey];\n" +
        "  var code = null;\n" +
        "  if (key.indexOf('hiker://page/') === 0) {\n" +
        "    code = __hiker('pageCode', key);\n" +
        "  } else if (key.indexOf('://') < 0) {\n" +
        "    code = __hiker('pageCode', cacheKey);\n" +
        "  } else if (key.indexOf('hiker://files/') === 0 || key.indexOf('file://') === 0) {\n" +
        "    code = readFile(key);\n" +
        "  } else if (key.indexOf('http://') === 0 || key.indexOf('https://') === 0) {\n" +
        "    code = __hiker('requireRemote', key, importParam);\n" +
        "  }\n" +
        "  if (code === null || code === undefined || code === '') { $.__cache[cacheKey] = {}; return {}; }\n" +
        "  var prev = $.exports, prevParam = $.importParam;\n" +
        "  var exp = {};\n" +
        "  $.exports = exp;\n" +
        "  $.importParam = importParam;\n" +
        "  $.__cache[cacheKey] = exp;\n" +
        "  try {\n" +
        "    if (typeof __hikerJavaCompat === 'function') {\n" +
        "      var __jcf = __hikerJavaCompat();\n" +
        "      try { var __hcsrc = __hiker('compat', String(code)); if (typeof __hcsrc === 'string' && __hcsrc.length) code = __hcsrc; } catch (eHc) {}\n" +
        "      (function (java, javax, android) { eval(code); })(__jcf.java, __jcf.javax, __jcf.android);\n" +
        "    } else {\n" +
        "      __globalEval(code);\n" +
        "    }\n" +
        "    exp = $.exports;\n" +
        "  } finally {\n" +
        "    $.exports = prev;\n" +
        "    $.importParam = prevParam;\n" +
        "  }\n" +
        "  if (exp === null || exp === undefined) exp = {};\n" +
        "  $.__cache[cacheKey] = exp;\n" +
        "  return exp;\n" +
        "};\n" +
        "$.importRequire = function(path, importParam, scope) {\n" +
        "  var m = $.require(path, importParam), dst = scope || $.hiker;\n" +
        "  if (m && typeof m === 'object') for (var k in m) if (Object.prototype.hasOwnProperty.call(m, k)) dst[k] = m[k];\n" +
        "  return m;\n" +
        "};\n" +
        "function require(c, options, version) {\n" +
        "  var key = String(c == null ? '' : c);\n" +
        "  if (key.indexOf('http://') === 0 || key.indexOf('https://') === 0) {\n" +
        "    var code = __hiker('requireRemote', key, options);\n" +
        "    if (code) return __globalEval(code);\n" +
        "    return undefined;\n" +
        "  }\n" +
        "  return $.require(c, options);\n" +
        "}\n" +
        "var __S0_MISS = '__hiker_s0_missing_7f3a__';\n" +
        "function __s0Get(raw, def) {\n" +
        "  if (raw === __S0_MISS || raw === undefined || raw === null || raw === '') return def;\n" +
        "  if (typeof raw !== 'string') return raw;\n" +
        "  try { return JSON.parse(raw); } catch (e) { return raw; }\n" +
        "}\n" +
        "var storage0 = {\n" +
        "  putVar: function(k, v) { putVar(k, JSON.stringify(v)); },\n" +
        "  getVar: function(k, def) { return __s0Get(getVar(k, __S0_MISS), def); },\n" +
        "  putMyVar: function(k, v, r) { putMyVar(k, JSON.stringify(v), r); },\n" +
        "  getMyVar: function(k, def, r) { return __s0Get(getMyVar(k, __S0_MISS, r), def); },\n" +
        "  setItem: function(k, v, r) { setItem(k, JSON.stringify(v), r); },\n" +
        "  getItem: function(k, def, r) { return __s0Get(getItem(k, __S0_MISS, r), def); },\n" +
        "  clearItem: function(k, r) { clearItem(k, r); },\n" +
        "  setPublicItem: function(k, v) { setPublicItem(k, JSON.stringify(v)); },\n" +
        "  getPublicItem: function(k, def) { return __s0Get(getPublicItem(k, __S0_MISS), def); },\n" +
        "  clearPublicItem: function(k) { clearPublicItem(k); }\n" +
        "};\n" +
        "storage0.clearVar = function(k) { clearVar(k); };\n" +
        "storage0.hasVar = function(k) { return getVar(k, __S0_MISS) !== __S0_MISS; };\n" +
        "storage0.clearMyVar = function(k, r) { clearMyVar(k, r); };\n" +
        "storage0.hasMyVar = function(k, r) { return getMyVar(k, __S0_MISS, r) !== __S0_MISS; };\n" +
        "var globalMap0 = storage0;\n" +
        // 手册 §07 fy_bridge_app / fba 网页桥在规则 JS 环境内的等价外观（UI 类能力安全降级）
        "var __fba = {\n" +
        "  parseLazyRule: function(u) { return parseLazyRule(u); },\n" +
        "  parseLazyRuleAsync: function(u, cb) { var r = parseLazyRule(u); if (typeof cb === 'function') cb(r); else if (typeof cb === 'string') __globalEval('var input=' + JSON.stringify(r) + ';' + cb); },\n" +
        "  getUa: function() { return getUa(); },\n" +
        "  isVideoOrMusic: function(u) { return isVideoOrMusic(u); },\n" +
        "  clearM3u8Ad: function(u) { return clearM3u8Ad(u, {}, null); },\n" +
        "  getVar: function(k) { return getVar(k); },\n" +
        "  putVar: function(k, v) { putVar(k, v); },\n" +
        "  clearVar: function(k) { clearVar(k); },\n" +
        "  getCookie: function(u) { return getCookie(u || MY_URL); },\n" +
        "  getHeaderUrl: function(u) { return getHeaderUrl(u); },\n" +
        "  getRequestHeaders: function(u) { return getRequestHeaders(u); },\n" +
        "  getCryptoJS: function() { return getCryptoJS(); },\n" +
        "  request: function(u, o) { return request(u, o); },\n" +
        "  request00: function(u, o) { return request00(u, o); },\n" +
        "  requestAsync: function(u, o, k, cb) { var r = request(u, o); if (typeof cb === 'function') cb(typeof k === 'string' ? k : u, r); },\n" +
        "  writeFile: function(p, c) { writeFile(p, c); },\n" +
        "  parseDomForHtml: function(h, r) { return pdfh(h, r); },\n" +
        "  parseDomForArray: function(h, r) { var a = pdfa(h, r); for (var i = 0; i < a.length; i++) { if (a[i] && a[i].__hikerDom) delete a[i].__hikerDom; } return JSON.stringify(a); },\n" +
        "  parsePaste: function(u) { return parsePaste(u); },\n" +
        "  refreshPage: function() { refreshPage(); },\n" +
        "  refreshX5Desc: function(r) { refreshX5Desc(r); },\n" +
        "  playVideo: function(u) { setResult([{title: '', url: u, col_type: 'video'}]); },\n" +
        "  playVideos: function(j) { try { var a = JSON.parse(j); setResult(a); } catch (e) {} },\n" +
        "  saveImage: function(u, t) { return saveImage(u, t); },\n" +
        "  setAppBarColor: function() {}, setWebTitle: function(t) { setPageTitle(t); }, setWebUa: function() {},\n" +
        "  showPic: function() {}, importRule: function() {}, openThirdApp: function() {},\n" +
        "  getInternalJs: function() { return ''; }, open: function() {}, newPage: function() {}, toDetailPage: function() {}\n" +
        "};\n" +
        "var fy_bridge_app = __fba, fba = __fba;\n";

    private static volatile String pluginCache;

    static {
        // 手册 §14/§15：URL path/query 与 header 值中的 .js: 在沙箱内按 input 求值
        HikerHttp.setJsEval(new HikerHttp.JsEval() {
            @Override
            public String eval(String js, String input) {
                try {
                    return new HikerRuntime()
                        .setType("eval")
                        .setInput(input == null ? "" : input)
                        .evalJs(js);
                } catch (Exception ignored) {
                    return null;
                }
            }
        });
    }

    private String ruleJson = "{}";
    private String url = "";
    private String type = "home";
    private String page = "";
    private String keyword = "";
    private String className = "";
    private String classUrl = "";
    private String paramsJson = "";
    private String input = null;
    private String resCode = null;
    private String callbackKey = UUID.randomUUID().toString();
    private String ticket = UUID.randomUUID().toString();
    private int timeoutMs = HikerSandbox.DEFAULT_TIMEOUT_MS;

    private HikerSession session;
    private HikerApi api;
    private HikerRuleParser.RuleLookup ruleLookup;

    /** C9: 跨规则查找（hiker://page/...?rule=标题）；为空时仅使用当前规则 */
    public HikerRuntime setRuleLookup(HikerRuleParser.RuleLookup lookup) {
        this.ruleLookup = lookup;
        return this;
    }

    public HikerRuntime setRuleJson(String ruleJson) {
        this.ruleJson = ruleJson == null || ruleJson.trim().isEmpty() ? "{}" : ruleJson;
        return this;
    }

    public HikerRuntime setUrl(String url) {
        this.url = url == null ? "" : url;
        return this;
    }

    public HikerRuntime setType(String type) {
        this.type = type == null ? "" : type;
        return this;
    }

    public HikerRuntime setPage(String page) {
        this.page = page == null ? "" : page;
        return this;
    }

    public HikerRuntime setKeyword(String keyword) {
        this.keyword = keyword == null ? "" : keyword;
        return this;
    }

    public HikerRuntime setClassName(String className) {
        this.className = className == null ? "" : className;
        return this;
    }

    public HikerRuntime setClassUrl(String classUrl) {
        this.classUrl = classUrl == null ? "" : classUrl;
        return this;
    }

    public HikerRuntime setParamsJson(String paramsJson) {
        this.paramsJson = paramsJson == null ? "" : paramsJson;
        return this;
    }

    public HikerRuntime setInput(String input) {
        this.input = input;
        return this;
    }

    /** C11: 只设置 getResCode() 返回值（页面 HTML），不注入 input 变量（与海阔 parseHome 一致） */
    public HikerRuntime setResCode(String resCode) {
        this.resCode = resCode;
        return this;
    }

    public HikerRuntime setCallbackKey(String callbackKey) {
        if (callbackKey != null && !callbackKey.isEmpty()) this.callbackKey = callbackKey;
        return this;
    }

    public HikerRuntime setTimeoutMs(int timeoutMs) {
        this.timeoutMs = timeoutMs > 0 ? timeoutMs : HikerSandbox.DEFAULT_TIMEOUT_MS;
        return this;
    }

    public String getCallbackKey() {
        return callbackKey;
    }

    public String getTicket() {
        return ticket;
    }

    /** 执行一段规则 JS（自动拼接全局变量与结果 API），返回本次会话状态 */
    /** Rhino 编译结果与执行作用域解耦，可跨全新 global 复用；小容量 LRU 控制内存占用 */
    private static final int SCRIPT_CACHE_MAX = 8;
    private static final Map<String, org.mozilla.javascript.Script> SCRIPT_CACHE =
        Collections.synchronizedMap(new LinkedHashMap<String, org.mozilla.javascript.Script>(16, 0.75f, true) {
            @Override
            protected boolean removeEldestEntry(Map.Entry<String, org.mozilla.javascript.Script> eldest) {
                return size() > SCRIPT_CACHE_MAX;
            }
        });

    public HikerSession runScript(String js) {
        HikerStore.install();
        session = new HikerSession();
        api = new HikerApi(session, ruleJson, ruleLookup);
        if (resCode != null) session.putResCode(callbackKey, resCode);
        else if (input != null) session.putResCode(callbackKey, input);
        final String script = buildScript(js);
        try {
            HikerSandbox.runInContext((cx, global) -> {
                ScriptableObject.putProperty(global, "__hiker", new NativeHiker(api));
                org.mozilla.javascript.Script compiled = SCRIPT_CACHE.get(script);
                if (compiled == null) {
                    compiled = cx.compileString(script, "hiker-rule", 1, null);
                    SCRIPT_CACHE.put(script, compiled);
                }
                compiled.exec(cx, global);
                return null;
            }, timeoutMs);
        } catch (IllegalStateException e) {
            if (!session.hasError()) session.setError(e.getMessage());
        }
        return session;
    }

    /** 执行 JS 并返回表达式结果字符串（供 .js: 选择器、@lazyRule、preRule 等使用） */
    public String evalJs(String js) {
        HikerStore.install();
        session = new HikerSession();
        api = new HikerApi(session, ruleJson, ruleLookup);
        if (resCode != null) session.putResCode(callbackKey, resCode);
        else if (input != null) session.putResCode(callbackKey, input);
        final String script = buildScript(js);
        final String[] holder = new String[1];
        try {
            HikerSandbox.runInContext((cx, global) -> {
                ScriptableObject.putProperty(global, "__hiker", new NativeHiker(api));
                Object v = cx.evaluateString(global, script, "hiker-eval", 1, null);
                holder[0] = jsValueToString(v);
                return null;
            }, timeoutMs);
        } catch (IllegalStateException e) {
            if (!session.hasError()) session.setError(e.getMessage());
        }
        if (holder[0] == null && session.hasError()) return "error:" + session.getError();
        return holder[0];
    }

    private static String jsValueToString(Object v) {
        if (v == null || HikerJs.isUndefined(v)) return "undefined";
        if (v instanceof String) return (String) v;
        if (v instanceof Number) {
            double d = ((Number) v).doubleValue();
            if (d == Math.rint(d) && Math.abs(d) < 1e15) return String.valueOf((long) d);
            return String.valueOf(d);
        }
        Object java = HikerJs.toJava(v);
        return String.valueOf(java);
    }

    private String buildScript(String js) {
        StringBuilder sb = new StringBuilder(2048);
        // 规范 §2：第一次求值 = allFunctions（159 API 包装 + alias）；此处一次性拼入同一作用域
        sb.append(PRELUDE);
        sb.append(HANDBOOK_EXT);
        // 规范 §3：业务前导（getMyRule → injectMap → MY_PARAMS → MY_TYPE → CALLBACK_KEY → MY_URL）
        StringBuilder head = new StringBuilder(1024);
        String safeRule = filterRuleJson(ruleJson);
        String displayName = extractJsonString(ruleJson, "displayName");
        head.append("let my_rule = ").append(HikerJs.jsString(safeRule)).append(";\n");
        head.append("const MY_RULE = JSON.parse(my_rule);\n");
        head.append("my_rule = null;\n");
        if (displayName != null && !displayName.isEmpty()) {
            head.append("const _displayName = ").append(HikerJs.jsString(displayName)).append(";\n");
            head.append("MY_RULE._title = MY_RULE.title; MY_RULE.title = _displayName || MY_RULE.title;\n");
        }
        String effectiveTitle = (displayName == null || displayName.isEmpty()) ? ruleTitle() : displayName;
        this.ticket = ticketFor(effectiveTitle);
        TICKET_TITLE.put(this.ticket, effectiveTitle);
        head.append("const MY_TICKET = ").append(HikerJs.jsString(ticket)).append(";\n");
        head.append(HikerJs.jsVar("MY_TITLE", effectiveTitle));
        head.append(HikerJs.jsVar("MY_NAME", "海阔视界"));
        head.append(HikerJs.jsVar("MY_DIR", ""));
        head.append("var FROM_HISTORY = false;\n");
        head.append(HikerJs.jsVar("MY_TYPE", type));
        head.append(HikerJs.jsVar("CALLBACK_KEY", callbackKey));
        head.append(HikerJs.jsVar("MY_URL", url));
        head.append(HikerJs.jsVar("MY_HOME", homeOf(url)));
        // 海阔规则中 MY_PAGE 常以 `MY_PAGE === 1` 严格判断首页/第 1 页，必须注入数字而非字符串
        String pageNum = page == null ? "" : page.trim();
        head.append("var MY_PAGE = ").append(pageNum.matches("\\d+") ? pageNum : HikerJs.jsString(page)).append(";\n");
        head.append(HikerJs.jsVar("MY_KEYWORD", keyword));
        head.append(HikerJs.jsVar("MY_CLASS_NAME", className));
        head.append(HikerJs.jsVar("MY_CLASS_URL", classUrl));
        head.append(HikerJs.jsVar("MY_YEAR_NAME", ""));
        head.append(HikerJs.jsVar("MY_YEAR_URL", ""));
        head.append(HikerJs.jsVar("MY_AREA_NAME", ""));
        head.append(HikerJs.jsVar("MY_AREA_URL", ""));
        head.append(HikerJs.jsVar("MY_SORT_NAME", ""));
        head.append(HikerJs.jsVar("MY_SORT_URL", ""));
        head.append(HikerJs.jsVar("MY_PATH", HikerStore.getPath("hiker://files/")));
        head.append(HikerJs.jsVar("MOBILE_UA", MOBILE_UA));
        head.append(HikerJs.jsVar("PC_UA", PC_UA));
        head.append("var MY_UA = {mobileUa: MOBILE_UA, pcUa: PC_UA};\n");
        String p = paramsJson == null ? "" : paramsJson.trim();
        head.append("var MY_PARAMS = {};\n");
        if (!p.isEmpty()) {
            // 非 JSON（如 key=value&...）不得让整个规则脚本因 SyntaxError 中断
            head.append("try { MY_PARAMS = JSON.parse(")
                .append(HikerJs.jsString(p)).append("); } catch (e) {}\n");
        }
        if (input != null) head.append(HikerJs.jsVar("input", input));
        // 规范 §3.10 appendLineVar：统计前导行数，供 setError 换算真实脚本行号
        int preLines = countPreludeLines(head.toString());
        sb.append("const MY_PRE_LINE = ").append(preLines).append(";\n");
        sb.append(head);
        String plugin = pluginJs();
        if (!plugin.isEmpty()) {
            sb.append(plugin);
            sb.append(PLUGIN_EXT);
        }
        String body = HikerJsCompat.rewriteJavaNames(HikerJsCompat.transform(js == null ? "" : js));
        sb.append("try {\n").append(body).append("\n} catch (e) {\n  setError(e);\n}\n");
        return sb.toString();
    }

    /** 规范 §3.10：统计以 const/var my_、MY_、input、CALLBACK_、eval(getJs、const _displayName 开头的前导行数 */
    private static int countPreludeLines(String s) {
        int count = 0;
        String[] lines = s.split("\n", -1);
        for (String line : lines) {
            String t = line.trim();
            if (t.startsWith("const my_") || t.startsWith("var my_")
                || t.startsWith("const MY_") || t.startsWith("var MY_")
                || t.startsWith("const _displayName") || t.startsWith("var input =")
                || t.startsWith("var CALLBACK_") || t.startsWith("eval(getJs")) {
                count++;
            }
        }
        return count;
    }

    /** 规范 getSimpleFilter：剔除 LitePal 持久化字段与 displayName/storage/lastUseTime */
    private static String filterRuleJson(String json) {
        if (json == null || json.isEmpty()) return "{}";
        int n = json.length();
        int i = 0;
        while (i < n && json.charAt(i) <= ' ') i++;
        if (i >= n || json.charAt(i) != '{') return json;
        StringBuilder out = new StringBuilder(n);
        out.append('{');
        i++;
        boolean first = true;
        while (i < n) {
            while (i < n && json.charAt(i) <= ' ') i++;
            if (i >= n) break;
            char c = json.charAt(i);
            if (c == '}') {
                out.append('}');
                break;
            }
            if (c == ',') {
                i++;
                continue;
            }
            int keyStart = i;
            int keyEnd = scanJsonString(json, i);
            if (keyEnd < 0) return json;
            String key = unescapeJsonKey(json.substring(keyStart + 1, keyEnd - 1));
            i = keyEnd;
            while (i < n && json.charAt(i) <= ' ') i++;
            if (i >= n || json.charAt(i) != ':') return json;
            int colon = i;
            i++;
            while (i < n && json.charAt(i) <= ' ') i++;
            int valStart = i;
            int valEnd = scanJsonValue(json, i);
            if (valEnd < 0) return json;
            i = valEnd;
            if ("displayName".equals(key) || "storage".equals(key) || "lastUseTime".equals(key)
                || "id".equals(key)) {
                continue;
            }
            if (!first) out.append(',');
            first = false;
            out.append(json, keyStart, colon + 1).append(json, valStart, valEnd);
        }
        return out.toString();
    }

    private static int scanJsonString(String s, int start) {
        if (start >= s.length() || s.charAt(start) != '"') return -1;
        for (int i = start + 1; i < s.length(); i++) {
            char c = s.charAt(i);
            if (c == '\\') { i++; continue; }
            if (c == '"') return i + 1;
        }
        return -1;
    }

    private static int scanJsonValue(String s, int start) {
        if (start >= s.length()) return -1;
        char c = s.charAt(start);
        if (c == '"') return scanJsonString(s, start);
        if (c == '{' || c == '[') {
            char close = c == '{' ? '}' : ']';
            int depth = 0;
            for (int i = start; i < s.length(); i++) {
                char x = s.charAt(i);
                if (x == '"') {
                    int end = scanJsonString(s, i);
                    if (end < 0) return -1;
                    i = end - 1;
                    continue;
                }
                if (x == c) depth++;
                else if (x == close) {
                    depth--;
                    if (depth == 0) return i + 1;
                }
            }
            return -1;
        }
        int i = start;
        while (i < s.length() && s.charAt(i) != ',' && s.charAt(i) != '}' && s.charAt(i) != ']') i++;
        return i;
    }

    private static String unescapeJsonKey(String s) {
        if (s.indexOf('\\') < 0) return s;
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (c == '\\' && i + 1 < s.length()) sb.append(s.charAt(++i));
            else sb.append(c);
        }
        return sb.toString();
    }

    /** 加载 Hikerurl.js 插件（$ / $.toString / $.fn.rule|lazyRule|param|x5Rule），失败时退化为空 */
    private static String pluginJs() {
        String cached = pluginCache;
        if (cached != null) return cached;
        String loaded = "";
        loaded += loadResource("hiker/Hikerurl.js");
        loaded += "\n" + loadResource("hiker/HikerJavaCompat.js");
        pluginCache = loaded;
        return loaded;
    }

    private static String loadResource(String name) {
        try (InputStream in = HikerRuntime.class.getClassLoader().getResourceAsStream(name)) {
            if (in == null) return "";
            ByteArrayOutputStream bos = new ByteArrayOutputStream();
            byte[] buf = new byte[4096];
            int n;
            while ((n = in.read(buf)) > 0) bos.write(buf, 0, n);
            return new String(bos.toByteArray(), StandardCharsets.UTF_8);
        } catch (Exception ignored) {
            return "";
        }
    }

    private String ruleTitle() {
        // 从 ruleJson 中提取 title（不依赖 Gson，避免额外耦合）
        String t = extractJsonString(ruleJson, "title");
        return t == null ? "" : t;
    }

    private static String extractJsonString(String json, String key) {
        if (json == null || json.isEmpty()) return null;
        try {
            JsonObject o = GSON.fromJson(json, JsonObject.class);
            if (o == null || !o.has(key) || o.get(key).isJsonNull()) return null;
            return o.get(key).isJsonPrimitive() ? o.get(key).getAsString() : null;
        } catch (Exception ignored) {
            return null;
        }
    }

    private static String homeOf(String url) {
        if (url == null || url.isEmpty()) return "";
        try {
            URL u = new URL(url);
            return u.getProtocol() + "://" + u.getHost() + "/";
        } catch (Exception e) {
            return "";
        }
    }

    private static final class NativeHiker extends BaseFunction {
        private final HikerApi api;

        NativeHiker(HikerApi api) {
            this.api = api;
        }

        @Override
        public Object call(Context cx, Scriptable scope, Scriptable thisObj, Object[] args) {
            return api.invoke(cx, scope, args);
        }
    }
}
