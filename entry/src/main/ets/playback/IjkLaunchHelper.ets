/**
 * IjkLaunchHelper —— 拉起独立 ijk 第三内核播放页。
 *
 * ijk 播放页在 EntryAbility 应用内路由栈打开（与 AVPlayer PlayerPage 一致），
 * 不新增独立 Ability，避免多一次界面跳转与后台服务复杂度。
 */
import { Router } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';

export interface IjkEpisodeParam {
  name: string;
  url: string;
}

export interface IjkLaunchParams {
  url: string;
  title: string;
  headers?: Record<string, string>;
  /** 上游是否已解析出真实直链与请求头（true 时 ijk 页不再重复走 SourceViewModel） */
  resolved?: boolean;
  /** 即使 url 形如 http(s) 也强制走源解析（详情页点击即跳转时传入，ep.url 可能是仍需解析的落地页） */
  forceSourceParse?: boolean;
  resumeMs?: number;
  episodes?: IjkEpisodeParam[];
  epIndex?: number;
  sourceKey?: string;
  flag?: string;
  vodId?: string;
  name?: string;
  pic?: string;
  speed?: number;
}

interface IjkInAppRouteOptions {
  url: string;
  params: Object;
}

/** 应用内路由直达 IJKPlayerPage，返回是否成功拉起 */
export function openIjkPlayer(uiRouter: Router, params: IjkLaunchParams, replace: boolean = false): Promise<boolean> {
  const payload: Record<string, Object> = {};
  payload['url'] = params.url;
  payload['title'] = params.title;
  if (params.headers !== undefined) { payload['headers'] = params.headers; }
  if (params.resolved !== undefined) { payload['resolved'] = params.resolved; }
  if (params.forceSourceParse !== undefined) { payload['forceSourceParse'] = params.forceSourceParse; }
  if (params.resumeMs !== undefined) { payload['resumeMs'] = params.resumeMs; }
  if (params.episodes !== undefined) { payload['episodes'] = params.episodes; }
  if (params.epIndex !== undefined) { payload['epIndex'] = params.epIndex; }
  if (params.sourceKey !== undefined) { payload['sourceKey'] = params.sourceKey; }
  if (params.flag !== undefined) { payload['flag'] = params.flag; }
  if (params.vodId !== undefined) { payload['vodId'] = params.vodId; }
  if (params.name !== undefined) { payload['name'] = params.name; }
  if (params.pic !== undefined) { payload['pic'] = params.pic; }
  if (params.speed !== undefined) { payload['speed'] = params.speed; }
  const opts: IjkInAppRouteOptions = { url: 'pages/IJKPlayerPage', params: payload as Object };
  const task: Promise<void> = replace ? uiRouter.replaceUrl(opts) : uiRouter.pushUrl(opts);
  return task.then((): boolean => {
    hilog.info(0x0001, 'IjkLaunch', 'open ijk page url=%{public}s', params.url);
    return true;
  }).catch((e: Object): boolean => {
    hilog.warn(0x0001, 'IjkLaunch', 'open ijk page failed: %{public}s', String(e));
    return false;
  });
}
