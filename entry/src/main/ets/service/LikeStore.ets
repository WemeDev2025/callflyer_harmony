/**
 * 点赞状态跨页同步。
 *
 * 场景：在「职业飞手库」里点赞/取消赞后，返回首页/附近飞手列表时，
 * 同一张飞手卡片的点赞态与点赞数需要立即是新的（服务端数据要等下次拉列表才变）。
 *
 * 两套通道：
 * 1. states + takeAll()：列表页 onPageShow 时取走并覆盖列表数据（供 ForEach 重建用）；
 * 2. AppStorage 里的 likeStoreVersion：每次 record 自增，PilotCard 用 @StorageProp + @Watch 订阅，
 *    这样即便列表页没走 onPageShow（页面复用、ForEach 未重建），屏幕上的卡片也能就地刷新。
 */
export interface LikeState {
  likeCount: number;
  likedByMe: boolean;
}

export class LikeStore {
  /** AppStorage 中的版本号键，写入即触发所有订阅的 PilotCard 同步 */
  static readonly VERSION_KEY: string = 'likeStoreVersion';

  private static states: Map<string, LikeState> = new Map<string, LikeState>();

  static record(openid: string, likeCount: number, likedByMe: boolean): void {
    if (!openid) {
      return;
    }
    const state: LikeState = { likeCount: likeCount, likedByMe: likedByMe };
    LikeStore.states.set(openid, state);
    // 通知订阅者：当前显示中的卡片立即同步，不必等页面 onPageShow
    const version: number = AppStorage.get<number>(LikeStore.VERSION_KEY) ?? 0;
    AppStorage.setOrCreate<number>(LikeStore.VERSION_KEY, version + 1);
  }

  /** 读取某位飞手最新的点赞态（不消费，供订阅方就地刷新） */
  static get(openid: string): LikeState | undefined {
    return LikeStore.states.get(openid);
  }

  /** 取走全部变更并清空（取出后由调用方消费一次） */
  static takeAll(): Map<string, LikeState> {
    const copy: Map<string, LikeState> = new Map<string, LikeState>();
    LikeStore.states.forEach((value: LikeState, key: string) => {
      copy.set(key, value);
    });
    LikeStore.states.clear();
    return copy;
  }

  static hasPending(): boolean {
    return LikeStore.states.size > 0;
  }
}
