/**
 * 点赞状态跨页同步。
 *
 * 场景：在「职业飞手库」里点赞/取消赞后，返回首页/附近飞手列表时，
 * 同一张飞手卡片的点赞态与点赞数需要立即是新的（服务端数据要等下次拉列表才变）。
 * PilotCard 点赞成功后把结果写进这里，列表页 onPageShow 时取走并覆盖本地数据。
 */
export interface LikeState {
  likeCount: number;
  likedByMe: boolean;
}

export class LikeStore {
  private static states: Map<string, LikeState> = new Map<string, LikeState>();

  static record(openid: string, likeCount: number, likedByMe: boolean): void {
    if (!openid) {
      return;
    }
    const state: LikeState = { likeCount: likeCount, likedByMe: likedByMe };
    LikeStore.states.set(openid, state);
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
