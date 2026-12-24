/**
 * @name 海阔url点击事件生成工具
 * @Author LoyDgIk
 * @version 2
 */
;(function (window) {
    "use strict";
    var [emptyUrl,lazyRule,rule,x5] = ["hiker://empty","@lazyRule=","@rule=","x5WebView://"];
    function Hikerurl(url,rule) {
        this.url = url==""?"":(url||emptyUrl);
        this.ruleOrdinary = rule||"";
    }
    function HikerurlC(url,rule) {
        return new Hikerurl(url,rule);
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
        if (typeof logX === 'string' && arguments.length > 1) {
            try {
                var args = Array.prototype.slice.call(arguments);
                return String(logX).replace(/%[sdf]/g, function(){
                    return String(args.shift());
                });
            } catch (e) {}
        }
        return typeof logX === 'string' ? logX : $.stringify(logX);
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
            return this.url + rule + (this.ruleOrdinary||"js:"+toStringFun(fun,this.parameter||arguments));
        },
        lazyRule: function(fun){
            return this.url + lazyRule + this.ruleOrdinary + ".js:"+toStringFun(fun,this.parameter||arguments);
        },
        x5Rule: function(fun){
            return (this.url==""?"":x5)+"javascript:var input="+JSON.stringify(this.url)+";" + toStringFun(fun,this.parameter||arguments);
        },
        input: function(fun){
            return 'input://' + JSON.stringify({
                value: this.url,
                hint: this.ruleOrdinary,
                js: toStringFun(fun,this.parameter||arguments)
            });
        },
        confirm: function(fun){
            return 'confirm://' + this.url + '.js:' + toStringFun(fun,this.parameter||arguments);
        },
        x5Lazy: function(fun){
            return 'x5Rule://' + this.url + '@' + toStringFun(fun,this.parameter||arguments);
        },
        webLazy: function(fun){
            return 'webRule://' + this.url + '@' + toStringFun(fun,this.parameter||arguments);
        },
        select: function(fun){
            var opts = Array.isArray(this.url) ? this.url : [];
            var p = this.parameter || arguments;
            var col = p.length > 1 ? p[1] : this.ruleOrdinary;
            var title = p.length > 2 ? p[2] : '';
            var sel = p.length > 3 ? p[3] : 0;
            return 'select://' + JSON.stringify({
                title: title,
                selectedIndex: sel,
                options: opts,
                col: col || 1,
                js: toStringFun(fun, Array.prototype.slice.call(p, 1))
            });
        },
        image: function(fun){
            var s = this.url;
            if (this.ruleOrdinary) s += '@headers=' + JSON.stringify(this.ruleOrdinary);
            var title = typeof MY_RULE !== 'undefined' && MY_RULE ? MY_RULE.title : undefined;
            s += '@js=$.hiker.MY_TITLE = ' + $.stringify(title) + ';' + toStringFun(fun,this.parameter||arguments);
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