// QuickJS NAPI 桥声明（libqjs_napi.so，MIT / quickjs-ng）
declare module 'libqjs_napi.so' {
  export function create(): number;
  export function eval(handle: number, code: string): string;
  export function call(handle: number, name: string, argsJson: string): string;
  export function destroy(handle: number): void;
  export function version(): string;
}
