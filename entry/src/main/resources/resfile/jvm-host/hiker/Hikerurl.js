/**
 * @name 海阔url点击事件生成工具
 * @Author LoyDgIk
 * @version 2
 */
;(function (window) {
    "use strict";
    var [emptyUrl,lazyRule,rule,x5] = ["hiker://empty","@lazyRule=","@rule=","x5WebView://"];
    function Hikerurl(url,rule,title,selectedIndex) {
        this.url = url==""?"":(url||emptyUrl);
        this.ruleOrdinary = rule||"";
        this._col = arguments.length > 1 ? rule : undefined;
        this._title = arguments.length > 2 ? title : undefined;
        this._selectedIndex = arguments.length > 3 ? selectedIndex : undefined;
        this._b64 = undefined;
    }
    function HikerurlC(url,rule,title,selectedIndex) {
        return new Hikerurl(url,rule,title,selectedIndex);
    }
    function toStringFun(fun,arg){
        arg = Array.isArray(arg)?arg:Array.prototype.slice.call(arg,1);
        var args = arg.map(item=>{
            if(typeof (item)=="function"||item===undefined||item===null){
                return String(item);
            }else{
                return JSON.stringify(item);
            }
        });
        return "("+fun+")(" + args.join(",") + ")";
    }
    /** 按 .b64(quote) 状态把 js 段包成 eval(base64Decode('...')) */
    function jsFun(ctx,fun,arg){
        var s = toStringFun(fun,arg);
        if (ctx && ctx._b64) {
            try {
                if (typeof base64Encode === 'function' && typeof base64Decode === 'function') {
                    return 'eval(base64Decode(' + ctx._b64 + base64Encode(s) + ctx._b64 + '))';
                }
            } catch (e) {}
        }
        return s;
    };
    var $ = HikerurlC;
    //静态方法
    $.toString = function(fun){
        if (arguments.length === 0) return '$';
        return toStringFun(fun,arguments);
    }
    $.hiker = window;
    $.exports = {};
    $.importParam = undefined;
    $.type = function(obj){
        if (obj === null) return 'null';
        if (obj === undefined) return 'undefined';
        if (Array.isArray(obj)) return 'array';
        if (obj instanceof Date) return 'date';
        if (obj instanceof RegExp) return 'regexp';
        if (obj instanceof Error) return 'error';
        return typeof obj;
    }
    $.stringify = function(data){
        if (typeof data === 'function') return String(data);
        if (Array.isArray(data)) return '[' + data.map(function(x){ return $.stringify(x); }).join(',') + ']';
        if (data && typeof data === 'object') {
            var keys = Object.keys(data);
            return '{' + keys.map(function(k){ return JSON.stringify(k) + ':' + $.stringify(data[k]); }).join(',') + '}';
        }
        return JSON.stringify(data);
    }
    $.log = function(logX){
        var out;
        if (typeof logX === 'string' && arguments.length > 1) {
            try {
                var args = Array.prototype.slice.call(arguments, 1);
                out = String(logX).replace(/%[sdf]/g, function(){
                    return String(args.shift());
                });
            } catch (e) { out = logX; }
        } else {
            out = typeof logX === 'string' ? logX : $.stringify(logX);
        }
        try { if (typeof log === 'function') log(out); } catch (e) {}
        return out;
    }
    $.dateFormat = function(date, text){
        var d = date instanceof Date ? date : new Date(date);
        var pad = function(n){ return n < 10 ? '0' + n : '' + n; };
        return String(text || 'yyyy-MM-dd HH:mm:ss')
            .replace(/yyyy/g, d.getFullYear())
            .replace(/MM/g, pad(d.getMonth() + 1))
            .replace(/dd/g, pad(d.getDate()))
            .replace(/HH/g, pad(d.getHours()))
            .replace(/mm/g, pad(d.getMinutes()))
            .replace(/ss/g, pad(d.getSeconds()));
    }
    //方法
    $.fn = {
        constructor: HikerurlC,
        __proto__:{
            toStringFun: toStringFun
        },
        rule: function(fun) {
            return this.url + rule + (this.ruleOrdinary||"js:"+jsFun(this,fun,this.parameter||arguments));
        },
        lazyRule: function(fun){
            return this.url + lazyRule + this.ruleOrdinary + ".js:"+jsFun(this,fun,this.parameter||arguments);
        },
        x5Rule: function(fun){
            return (this.url==""?"":x5)+"javascript:var input="+JSON.stringify(this.url)+";" + jsFun(this,fun,this.parameter||arguments);
        },
        input: function(fun){
            return 'input://' + JSON.stringify({
                value: this.url,
                hint: this.ruleOrdinary,
                js: jsFun(this,fun,this.parameter||arguments)
            });
        },
        confirm: function(fun){
            return 'confirm://' + this.url + '.js:' + jsFun(this,fun,this.parameter||arguments);
        },
        x5Lazy: function(fun){
            return 'x5Rule://' + this.url + '@' + jsFun(this,fun,this.parameter||arguments);
        },
        webLazy: function(fun){
            return 'webRule://' + this.url + '@' + jsFun(this,fun,this.parameter||arguments);
        },
        select: function(fun){
            var opts = Array.isArray(this.url) ? this.url : [];
            var p = this.parameter || arguments;
            var col = this._col !== undefined ? this._col : (p.length > 1 ? p[1] : this.ruleOrdinary);
            var title = this._title !== undefined ? this._title : (p.length > 2 ? p[2] : '');
            var sel = this._selectedIndex !== undefined ? this._selectedIndex : (p.length > 3 ? p[3] : 0);
            return 'select://' + JSON.stringify({
                title: title,
                selectedIndex: sel,
                options: opts,
                col: col || 1,
                js: jsFun(this,fun, Array.prototype.slice.call(p, 1))
            });
        },
        image: function(fun){
            var s = this.url;
            if (this.ruleOrdinary) s += '@headers=' + JSON.stringify(this.ruleOrdinary);
            var title = (typeof $.hiker !== 'undefined' && $.hiker && $.hiker.MY_RULE)
                ? $.hiker.MY_RULE.title
                : (typeof MY_RULE !== 'undefined' && MY_RULE ? MY_RULE.title : undefined);
            s += '@js=$.hiker.MY_TITLE = ' + $.stringify(title) + ';' + jsFun(this,fun,this.parameter||arguments);
            return s;
        },
        b64: function(quote){
            this._b64 = quote || '"';
            return this;
        },
        param: function(){
            this.parameter = Array.prototype.slice.call(arguments);
            return this;
        }
    }
    Hikerurl.prototype = HikerurlC.prototype = $.fn;
    if(typeof (window.$) === 'undefined') {
        //对外接口
        window.$ = $;
    }
})(this);