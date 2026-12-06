/**
 * BridgeRegistry - NAPI 原生函数桥的统一注册入口
 * QuickJsEngine 与 DrpyEngine 共用，保证 C++ 侧 g_bridgeRef 只注册一次。
 */
import qjs from 'libqjs_napi.so';
import * as JsBridge from './JsBridge';

let registered: boolean = false;

export function ensureBridgeRegistered(): void {
  if (registered) return;
  const bridge: Record<string, Object> = {
    'joinUrl': (argsJson: string): string => {
      const a: string[] = JSON.parse(argsJson) as string[];
      return JsBridge.nativeJoinUrl(a[0], a[1]);
    },
    'pdfh': (argsJson: string): string => {
      const a: string[] = JSON.parse(argsJson) as string[];
      return JsBridge.nativePdfh(a[0], a[1]);
    },
    'pd': (argsJson: string): string => {
      const a: string[] = JSON.parse(argsJson) as string[];
      return JsBridge.nativePd(a[0], a[1], a[2]);
    },
    'pdfa': (argsJson: string): string => {
      const a: string[] = JSON.parse(argsJson) as string[];
      return JsBridge.nativePdfa(a[0], a[1]);
    },
    'pdfla': (argsJson: string): string => {
      const a: string[] = JSON.parse(argsJson) as string[];
      return JsBridge.nativePdfla(a[0], a[1], a[2], a[3], a[4]);
    },
    'aesX': (argsJson: string): string => {
      const a: Object[] = JSON.parse(argsJson) as Object[];
      return JsBridge.nativeAesX(String(a[0]), a[1] as boolean, String(a[2]),
        a[3] as boolean, String(a[4]), String(a[5]), a[6] as boolean);
    },
    'base64Encode': (argsJson: string): string => {
      const a: string[] = JSON.parse(argsJson) as string[];
      return JsBridge.nativeBase64Encode(a[0]);
    },
    'base64Decode': (argsJson: string): string => {
      const a: string[] = JSON.parse(argsJson) as string[];
      return JsBridge.nativeBase64Decode(a[0]);
    },
    'md5': (argsJson: string): string => {
      const a: string[] = JSON.parse(argsJson) as string[];
      return JsBridge.nativeMd5(a[0]);
    }
  };
  qjs.registerBridge(bridge);
  registered = true;
}
