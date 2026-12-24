import promptAction from '@ohos.promptAction';
import pasteboard from '@ohos.pasteboard';
import call from '@ohos.telephony.call';
import vibrator from '@ohos.vibrator';
import window from '@ohos.window';
import router from '@ohos.router';
import { matrix4, curves } from '@kit.ArkUI';
import { likeProfile, unlikeProfile } from '../service/ApiService';
import AuthService from '../service/AuthService';
import { LikeStore } from '../service/LikeStore';
import ConfigurationConstant from '@ohos.app.ability.ConfigurationConstant';

const DEFAULT_AVATAR = 'https://wetofly.com/data/image/avatar_placeholder.webp';

// 官方 runWithAnimation 实现（对齐 CommonModel.ets）
const uiContext: UIContext | undefined = AppStorage.get('uiContext');
function runWithAnimation(fn: Function, duration: number = 300, curve: Curve = Curve.Smooth): void {
  if (uiContext) {
    uiContext.animateTo({ duration: duration, curve: curve }, () => {
      fn();
    });
  } else {
    fn();
  }
}

export class PilotCardData {
  openid: string = '';
  nickname: string = '';
  avatar: string = '';
  city: string = '';
  userRole: string = '';
  roleLabel: string = '';
  licenseType: string = '';
  licenseStatus: string = '';
  pilotCode: string = '';
  company: string = '';
  position: string = '';
  droneModel: string = '';
  businessScopeText: string = '';
  recentActiveText: string = '';
  likeCount: number = 0;
  likedByMe: boolean = false;
  phone: string = '';
  wechatId: string = '';
  douyinId: string = '';
  distanceText: string = '';
  isNew: boolean = false;
  // 作业数据
  workMu: number | null = null;
  workKg: number | null = null;
  // 机型图片
  droneImages: string[] = [];
  // 视频号（鸿蒙无法跳转，保留字段但不在UI显示）
  channelsId: string = '';
  // 机构认证
  institutionId: string = '';
  licenseUrl: string = '';
  // 执照是否已核验 / 是否允许公开（飞手在资料里可关闭）
  licenseVerified?: boolean;
  licensePublic?: boolean;
  // 飞手上传的坐标（有值才显示定位入口，点击用飞手地图展示其位置）
  latitude?: number;
  longitude?: number;
}

// ─── 图片预览弹窗参数 ─────────────────────────────────────────────────────────
// （已移除，改用 CustomDialogController 方案）

// ─── 图片预览器状态管理（@Observed）────────────────────────────────────────────
@Observed
class ImagePreviewModel {
  // 变换矩阵（官方实现使用 matrix 控制缩放）
  matrix: matrix4.Matrix4Transit = matrix4.identity().copy();
  // 当前缩放值
  curScale: number = 1;
  // 当前偏移 X
  curOffsetX: number = 0;
  // 当前偏移 Y
  curOffsetY: number = 0;
  // 上次缩放值（手势结束时固化）
  lastScale: number = 1;
  // 上次偏移 X
  lastOffsetX: number = 0;
  // 上次偏移 Y
  lastOffsetY: number = 0;
  // 最小缩放
  minScale: number = 0.5;
  // 最大缩放
  maxScale: number = 3;
  // 默认缩放（fit to screen）
  defaultScale: number = 1;
  // 缩放中心百分比 X（相对于图片内容）
  centerX: number = 0.5;
  // 缩放中心百分比 Y
  centerY: number = 0.5;
  // 缩放中心（官方实现）
  center: number[] = [0.5, 0.5];
  // 屏幕宽度
  screenWidth: number = 360;
  // 屏幕高度
  screenHeight: number = 780;
  // 当前图片显示宽度（fit 之后）
  imageWidth: number = 300;
  // 当前图片显示高度
  imageHeight: number = 200;
  // 是否禁用 Swiper 切换
  isDisableSwipe: boolean = false;
  // 是否到达边界
  isArriveBoundary: boolean = false;

  // 偏移范围
  maxOffsetX: number = 0;
  minOffsetX: number = 0;
  maxOffsetY: number = 0;
  minOffsetY: number = 0;

  // 增量计算基准（捏合手势中）
  private prevPinchOffsetX: number = 0;
  private prevPinchOffsetY: number = 0;

  // 手势结束，固化当前状态
  // 注意：参考代码中 gestureEnd 不调用 pictureBoundaryRestriction
  // 边界处理只在手势进行中实时应用，不在结束时修改 lastOffset
  gestureEnd(): void {
    this.lastScale = this.curScale;
    this.lastOffsetX = this.curOffsetX;
    this.lastOffsetY = this.curOffsetY;
  }

  // 重置偏移
  offsetReset(): void {
    this.curOffsetX = 0;
    this.curOffsetY = 0;
    this.lastOffsetX = 0;
    this.lastOffsetY = 0;
  }

  // 重置图片（切图时调用）- 官方版本带延迟
  imageReset(): void {
    setTimeout(() => {
      this.matrix = matrix4.identity().scale({
        x: this.defaultScale,
      }).copy();
      this.lastScale = this.defaultScale;
      this.offsetReset();
    }, 200);
    AppStorage.setOrCreate('isImgDefaultSize', true);
  }

  // 官方 pictureScaling 方法：更新变换矩阵
  pictureScaling(scale: number): void {
    this.matrix = matrix4.identity().scale({
      x: scale,
      y: scale
    }).copy();
  }

  // 计算偏移范围（根据当前 scale + 图片尺寸 + 屏幕尺寸）
  evaluateOffsetRange(): void {
    let scaledImageWidth = this.imageWidth * this.curScale;
    let scaledImageHeight = this.imageHeight * this.curScale;

    // X 轴边界
    if (scaledImageWidth > this.screenWidth) {
      let maxX = (scaledImageWidth - this.screenWidth) / 2;
      this.maxOffsetX = maxX;
      this.minOffsetX = -maxX;
    } else {
      this.maxOffsetX = 0;
      this.minOffsetX = 0;
    }

    // Y 轴边界
    if (scaledImageHeight > this.screenHeight) {
      let maxY = (scaledImageHeight - this.screenHeight) / 2;
      this.maxOffsetY = maxY;
      this.minOffsetY = -maxY;
    } else {
      this.maxOffsetY = 0;
      this.minOffsetY = 0;
    }
  }

  // 计算缩放中心相对于图片的百分比位置（官方版本）
  evaluateCenter(centerX: number, centerY: number): [number, number] {
    let imgDisplayWidth = this.imageWidth * this.lastScale;
    let imgDisplayHeight = this.imageHeight * this.lastScale;
    let imgX = (this.screenWidth - imgDisplayWidth) / 2 + this.lastOffsetX;
    let imgY = (this.screenHeight - imgDisplayHeight) / 2 + this.lastOffsetY;
    let cX = Math.max((centerX - imgX) / imgDisplayWidth, 0);
    let cY = Math.max((centerY - imgY) / imgDisplayHeight, 0);
    return [cX, cY];
  }

  // 官方 onScale 方法：核心缩放计算（从 pinchGestureUpdate 提取）
  onScale(scale: number, offX: number, offY: number): void {
    // 边界限制
    if (this.lastScale * scale > this.maxScale) {
      this.curScale = this.maxScale;
    } else if (this.lastScale * scale < this.minScale) {
      this.curScale = this.minScale;
    } else {
      this.curScale = this.lastScale * scale;
    }
    // 防止刚好等于 maxScale 时出现边界问题（官方精度处理）
    if (this.lastScale * scale === this.maxScale) {
      this.curScale -= 0.001;
    }
    this.evaluateOffsetRange();

    // 核心偏移公式（跟手原理）
    if (this.curScale < this.maxScale) {
      this.curOffsetY =
        (this.lastOffsetY + offY) + (0.5 - this.centerY) * this.imageHeight * (1 - scale) * this.lastScale;
      this.curOffsetX =
        (this.lastOffsetX + offX) + (0.5 - this.centerX) * this.imageWidth * (1 - scale) * this.lastScale;
    }

    // 移动中未到达边界
    this.isArriveBoundary = false;
    // 未到达边界时禁止 Swiper 切换
    if (!this.isArriveBoundary) {
      this.isDisableSwipe = true;
    }
  }

  // 捏合手势开始：记录缩放中心点
  pinchGestureStart(pinchCenterX: number, pinchCenterY: number): void {
    this.center = this.evaluateCenter(pinchCenterX, pinchCenterY);
    this.centerX = 1 - this.center[0];
    this.centerY = 1 - this.center[1];
    // 重置增量计算基准
    this.prevPinchOffsetX = 0;
    this.prevPinchOffsetY = 0;
    AppStorage.setOrCreate('isImgDefaultSize', false);
  }

  // 捏合手势移动中：更新 scale + offset（官方版本）
  pinchGestureUpdate(scale: number, offX: number, offY: number): boolean {
    // 计算每帧增量（累积值 - 上次累积值）
    let deltaX = offX - this.prevPinchOffsetX;
    let deltaY = offY - this.prevPinchOffsetY;
    this.prevPinchOffsetX = offX;
    this.prevPinchOffsetY = offY;

    // 调用官方 onScale 方法
    this.onScale(scale, deltaX, deltaY);

    // 更新 matrix（官方实现）
    this.pictureScaling(this.curScale);

    // 放大时禁止 Swiper 切换
    if (this.curScale > this.defaultScale) {
      this.isDisableSwipe = true;
    }

    // 边界限制
    this.pictureBoundaryRestriction();
    return this.isDisableSwipe;
  }

  // 捏合手势结束（官方版本带动画回弹）
  pinchGestureEnd(): void {
    runWithAnimation(() => {
      // 小于默认尺寸则回弹到 1
      if (this.curScale <= this.defaultScale) {
        this.pictureScaling(this.defaultScale);
        this.imageReset();
      } else if (this.curScale >= this.maxScale) {
        this.curScale -= 0.1;
        this.pictureScaling(this.curScale);
      }
      this.gestureEnd();
    });
  }

  // 单指滑动更新（官方版本调用 onScale）
  panGestureUpdate(offX: number, offY: number): boolean {
    // 官方版本直接调用 onScale，但 scale=1 不改变缩放
    this.onScale(1, offX, offY);
    this.pictureBoundaryRestriction();
    return this.isDisableSwipe;
  }

  // 边界限制（完全对齐参考代码 CommonModel.ets）
  pictureBoundaryRestriction(): void {
    // 先处理边界超出（X轴）
    if (this.curOffsetX > this.maxOffsetX) {
      this.curOffsetX = this.maxOffsetX;
      this.isDisableSwipe = false;
      this.isArriveBoundary = true;
    } else if (this.curOffsetX < this.minOffsetX) {
      this.curOffsetX = this.minOffsetX;
      this.isDisableSwipe = false;
      this.isArriveBoundary = true;
    }
    // 先处理边界超出（Y轴）
    if (this.curOffsetY > this.maxOffsetY) {
      this.curOffsetY = this.maxOffsetY;
    } else if (this.curOffsetY < this.minOffsetY) {
      this.curOffsetY = this.minOffsetY;
    }
    // 图片小于屏幕时，强制居中（居中逻辑写在边界处理之后）
    let scaledW = this.imageWidth * this.curScale;
    let scaledH = this.imageHeight * this.curScale;
    if (scaledW <= this.screenWidth) {
      this.curOffsetX = 0;
    }
    if (scaledH <= this.screenHeight) {
      this.curOffsetY = 0;
    }
  }

  // 双击切换缩放（官方版本带动画）
  doubleTapGesture(tapX: number, tapY: number, tapScale: number): boolean {
    let curRatio: number = 1;
    let center = this.evaluateCenter(tapX, tapY);
    this.centerX = 1 - center[0];
    this.centerY = 1 - center[1];

    if (this.lastScale > this.defaultScale) {
      // 恢复默认尺寸
      runWithAnimation(() => {
        this.pictureScaling(this.defaultScale);
        this.offsetReset();
      });
      curRatio = this.defaultScale;
      this.isDisableSwipe = false;
      AppStorage.setOrCreate('isImgDefaultSize', true);
    } else {
      // 放大到 maxScale
      runWithAnimation(() => {
        this.onScale(tapScale, 0, 0);
        this.pictureScaling(this.maxScale);
        this.offsetReset();
      });
      curRatio = this.maxScale;
      this.isDisableSwipe = true;
      AppStorage.setOrCreate('isImgDefaultSize', false);
    }
    this.lastScale = curRatio;
    return this.isDisableSwipe;
  }
}

// ─── 全屏图片预览（@CustomDialog + 系统蒙层，蒙层动画与内容同拍，同共创榜单弹窗）───
@CustomDialog
export struct ImagePreviewDialog {
  controller?: CustomDialogController;
  imageUrls: string[] = [];
  startIndex: number = 0;

  @State currentIndex: number = 0;
  @State showUI: boolean = true;
  // 整层（蒙层 + 图片 + 顶栏）的透明度：只由它驱动淡入淡出
  @State layerOpacity: number = 0;
  // 进场时序：蒙层先压黑，图片随后淡入并轻微放大，顶栏按钮最后浮现
  @State imageOpacity: number = 0;
  @State imageScale: number = 0.92;
  @State uiOpacity: number = 0;
  // 只给底部圆点用：滑动开始就切；currentIndex 是 Swiper 的受控 index，动画中不能动
  @State dotIndex: number = 0;
  private openTimerA: number = -1;
  private openTimerB: number = -1;
  private closing: boolean = false;
  // 缓存窗口对象：状态栏改色同步生效，避免 promise 往返造成的延迟
  private cachedWin: window.Window | undefined = undefined;
  private fadeInterval: number = -1;
  private static readonly FADE_IN_MS: number = 220;
  private static readonly FADE_OUT_MS: number = 240;
  // 每个图片独立的预览模型（用数组对应多图）
  @State previewModels: ImagePreviewModel[] = [];
  @StorageLink('colorMode') colorMode: ConfigurationConstant.ColorMode = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  aboutToAppear() {
    this.currentIndex = this.startIndex;
    this.dotIndex = this.startIndex;
    this.initModels();
    // 蒙层铺满整块屏幕（含系统状态栏那条区域）：预览期间切沉浸布局 + 透明状态栏，
    // 整层（蒙层/图片/✕/状态栏底）只由 layerOpacity 一个值驱动，任意一帧深浅完全一致
    // 进来直接是整屏黑（不做淡入），这样切沉浸布局时页面位置的变化被纯黑挡住，看不到跳动
    this.layerOpacity = 0;
    this.imageOpacity = 0;
    this.imageScale = 0.92;
    this.uiOpacity = 0;
    this.enterImmersive();
    // 时序动画：蒙层 150ms 压黑 → 60ms 后图片从 0.92 放大淡入 260ms → 顶栏按钮 200ms 后浮现
    animateTo({ duration: 150, curve: Curve.EaseOut }, () => {
      this.layerOpacity = 1;
    });
    this.openTimerA = setTimeout(() => {
      animateTo({ duration: 260, curve: Curve.Friction }, () => {
        this.imageOpacity = 1;
        this.imageScale = 1;
      });
    }, 60);
    this.openTimerB = setTimeout(() => {
      animateTo({ duration: 180, curve: Curve.EaseOut }, () => {
        this.uiOpacity = 1;
      });
    }, 200);
  }

  aboutToDisappear() {
    this.stopFade();
    this.exitImmersive();
  }

  private enterImmersive(): void {
    const win = this.cachedWin;
    if (win !== undefined) {
      this.applyImmersive(win);
      return;
    }
    try {
      window.getLastWindow(getContext(this)).then((w: window.Window) => {
        this.applyImmersive(w);
      });
    } catch (e) {}
  }

  private applyImmersive(win: window.Window): void {
    this.cachedWin = win;
    // 沉浸布局会让页面内容整体上移一个状态栏高度：把同样的位移下发给宿主页面，
    // 页面位置保持不动（切换瞬间被整屏黑蒙层盖住，看不到位移）
    let shiftVp = 0;
    try {
      const area: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      shiftVp = px2vp(area.topRect.height);
    } catch (e) {}
    AppStorage.setOrCreate('previewPageShiftVp', shiftVp);
    try {
      win.setWindowLayoutFullScreen(true);
      const props: window.SystemBarProperties = {
        statusBarColor: '#00000000',
        statusBarContentColor: '#FFFFFF'
      };
      win.setWindowSystemBarProperties(props);
    } catch (e) {}
  }

  private exitImmersive(): void {
    AppStorage.setOrCreate('previewPageShiftVp', 0);
    const win = this.cachedWin;
    if (win === undefined) {
      this.applyPageStatusBar();
      return;
    }
    try {
      win.setWindowLayoutFullScreen(false);
    } catch (e) {}
    this.applyPageStatusBar();
  }

  private closePreview(): void {
    if (this.closing) {
      return;
    }
    this.closing = true;
    if (this.openTimerA >= 0) { clearTimeout(this.openTimerA); this.openTimerA = -1; }
    if (this.openTimerB >= 0) { clearTimeout(this.openTimerB); this.openTimerB = -1; }
    // 整层（含状态栏那条）一起淡出，淡完再把布局和位移一次性还原：蒙层已经透明，
    // 页面位移和窗口布局在同一帧抵消，观感上没有回弹
    this.runFade(ImagePreviewDialog.FADE_OUT_MS, 1, 0, () => {
      this.exitImmersive();
      this.controller?.close();
    });
  }

  // 整层（蒙层 + 图片 + ✕）的透明度动画
  private runFade(durationMs: number, from: number, to: number, onDone?: () => void): void {
    this.stopFade();
    const start = Date.now();
    const tick = () => {
      const t = Math.min(1, (Date.now() - start) / durationMs);
      this.layerOpacity = from + (to - from) * t;   // 蒙层、图片、✕ 一起
      if (t >= 1) {
        this.stopFade();
        onDone?.();
      }
    };
    tick();
    this.fadeInterval = setInterval(tick, 16);
  }

  private stopFade(): void {
    if (this.fadeInterval >= 0) {
      clearInterval(this.fadeInterval);
      this.fadeInterval = -1;
    }
  }

  // 状态栏恢复成页面底色（深浅色各自适配）
  private applyPageStatusBar(): void {
    try {
      const isDark = this.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      const props: window.SystemBarProperties = {
        statusBarColor: isDark ? '#FF121212' : '#FFE7F8FC',
        statusBarContentColor: isDark ? '#FFFFFF' : '#14233a'
      };
      const win = this.cachedWin;
      if (win !== undefined) {
        win.setWindowSystemBarProperties(props);
      } else {
        window.getLastWindow(getContext(this)).then((w) => {
          w.setWindowSystemBarProperties(props);
        });
      }
    } catch (e) {}
  }

  // 初始化每个图片的预览模型
  initModels(): void {
    // 同步获取屏幕尺寸（getLastWindow 同步调用有时可用）
    let screenW = 360;
    let screenH = 780;
    try {
      window.getLastWindow(getContext(this)).then((win) => {
        const rect = win.getWindowProperties().windowRect;
        screenW = px2vp(rect.width);
        screenH = px2vp(rect.height);
        // 立即同步到已有模型
        this.previewModels.forEach(model => {
          model.screenWidth = screenW;
          model.screenHeight = screenH;
        });
      });
    } catch (_) {}

    // 创建模型：imageHeight 设为 screenH（按屏幕高度预估，足以触发 Y 轴边界计算）
    this.previewModels = this.imageUrls.map(() => {
      const model = new ImagePreviewModel();
      model.imageWidth = screenW;   // 宽占满屏幕
      model.imageHeight = screenH;  // 高按屏幕高度（过度估计，确保能计算 maxOffsetY）
      model.screenWidth = screenW;
      model.screenHeight = screenH;
      return model;
    });
  }

  // 切换图片时重置目标图片的状态
  onSwiperChange(index: number): void {
    this.currentIndex = index;
    this.dotIndex = index;
    // 确保新索引有模型
    while (this.previewModels.length <= index) {
      this.previewModels.push(new ImagePreviewModel());
    }
    this.previewModels[index].imageReset();
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      // 图片 Swiper
      Swiper() {
        ForEach(this.imageUrls, (url: string, index: number) => {
          Image(url)
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Contain)
            .transform(this.previewModels[index]?.matrix ?? matrix4.identity().copy())
            .translate({
              x: this.previewModels[index]?.curOffsetX ?? 0,
              y: this.previewModels[index]?.curOffsetY ?? 0
            })
            .onComplete((event) => {
              // 图片加载完成后，用真实尺寸更新 model
              if (event && event.width > 0 && event.height > 0 && this.previewModels[index]) {
                const model = this.previewModels[index];
                const w = event.width;
                const h = event.height;
                // 计算 fit 到屏幕后的尺寸（与 initModels 逻辑一致）
                const widthRatio = model.screenWidth / w;
                const heightRatio = model.screenHeight / h;
                const scaleRatio = Math.min(widthRatio, heightRatio);
                model.imageWidth = w * scaleRatio;
                model.imageHeight = h * scaleRatio;
                // 动态计算 maxScale：能放大到屏幕的 2.5 倍（更大的拖动范围）
                const widthRatio2 = (model.screenWidth * 2.5) / model.imageWidth;
                const heightRatio2 = (model.screenHeight * 2.5) / model.imageHeight;
                model.maxScale = Math.min(widthRatio2, heightRatio2, 5);
                this.previewModels = [...this.previewModels];
              }
            })
            .parallelGesture(
              GestureGroup(
                GestureMode.Exclusive,
                // 单指拖动（放大状态平移）
                PanGesture({ fingers: 1, distance: this.previewModels[index]?.isDisableSwipe ? 3 : 50 })
                  .onActionUpdate((event: GestureEvent) => {
                    if (this.previewModels[index]) {
                      let isDisable = this.previewModels[index].panGestureUpdate(event.offsetX, event.offsetY);
                      this.previewModels = [...this.previewModels];
                    }
                  })
                  .onActionEnd(() => {
                    if (this.previewModels[index]) {
                      this.previewModels[index].gestureEnd();
                      this.previewModels = [...this.previewModels];
                    }
                  }),
                // 双指捏合缩放
                PinchGesture({ fingers: 2, distance: 1 })
                  .onActionStart((event: GestureEvent) => {
                    if (this.previewModels[index]) {
                      this.previewModels[index].pinchGestureStart(event.pinchCenterX, event.pinchCenterY);
                    }
                  })
                  .onActionUpdate((event: GestureEvent) => {
                    if (this.previewModels[index]) {
                      this.previewModels[index].pinchGestureUpdate(event.scale, event.offsetX, event.offsetY);
                      this.previewModels = [...this.previewModels];
                    }
                  })
                  .onActionEnd(() => {
                    if (this.previewModels[index]) {
                      this.previewModels[index].pinchGestureEnd();
                      this.previewModels = [...this.previewModels];
                    }
                  }),
                // 双击：切换默认 ↔ 最大缩放
                TapGesture({ count: 2 })
                  .onAction((event: GestureEvent) => {
                    if (this.previewModels[index]) {
                      let isDisable = this.previewModels[index].doubleTapGesture(
                        event.fingerList[0].displayX,
                        event.fingerList[0].displayY,
                        event.scale
                      );
                      // 触发响应式更新（创建新数组引用）
                      this.previewModels = [...this.previewModels];
                    }
                  })
              ), GestureMask.Normal
            )
        })
      }
      .index(this.currentIndex)
      .indicator(false)
      .loop(false)
      .duration(300)
      .disableSwipe(this.previewModels[this.currentIndex]?.isDisableSwipe ?? false)
      .onClick(() => { this.closePreview(); })
      // 滑动一开始就把圆点切到目标页，不等动画结束
      .onAnimationStart((index: number, targetIndex: number) => {
        if (targetIndex !== undefined && targetIndex >= 0) {
          this.dotIndex = targetIndex;
        }
      })
      .onChange((index: number) => this.onSwiperChange(index))
      .width('100%')
      .height('100%')
      .opacity(this.imageOpacity)
      .scale({ x: this.imageScale, y: this.imageScale })

      // 底部指示点：用撑满高度、底部对齐的 Column 定位，Stack 里的 alignSelf 不可靠
      if (this.showUI && this.imageUrls.length > 1) {
        Column() {
          Row() {
            ForEach(this.imageUrls, (_url: string, idx: number) => {
              Circle({ width: 7, height: 7 })
                .fill(idx === this.dotIndex ? '#FFFFFF' : 'rgba(255,255,255,0.4)')
                .margin({ left: 4, right: 4 })
            }, (_url: string, idx: number) => `${idx}_${idx === this.dotIndex}`)
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)
          .padding({ bottom: 40 })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.End)
        .alignItems(HorizontalAlign.Center)
        .hitTestBehavior(HitTestMode.None)
        .opacity(this.uiOpacity)
      }
    }
    .width('100%')
    .height('100%')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .backgroundColor(Color.Black)
    .opacity(this.layerOpacity)
  }
}

// ─── PilotCard ───────────────────────────────────────────────────────────────
@Component
export struct PilotCard {
  // 颜色模式监听（跟随系统深浅色）
  @StorageLink('colorMode') colorMode: ConfigurationConstant.ColorMode = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  // 跨页点赞同步：任何页面点赞/取消赞后，本卡片就地刷新（不依赖所在页 onPageShow 与 ForEach 重建）
  @StorageProp('likeStoreVersion') @Watch('onLikeStoreVersionChanged') likeStoreVersion: number = 0;

  // 用户数据
  user: PilotCardData = {
    openid: '',
    nickname: '',
    avatar: '',
    city: '',
    userRole: '',
    roleLabel: '',
    licenseType: '',
    licenseStatus: '',
    pilotCode: '',
    company: '',
    position: '',
    droneModel: '',
    businessScopeText: '',
    recentActiveText: '',
    likeCount: 0,
    likedByMe: false,
    phone: '',
    wechatId: '',
    douyinId: '',
    distanceText: '',
    isNew: false,
    workMu: null,
    workKg: null,
    droneImages: [],
    channelsId: '',
    institutionId: '',
    licenseUrl: '',
  };
  // 是否显示距离标签（附近飞手用）
  showDistance: boolean = false;
  // 是否显示操作按钮（拨号/微信）
  showActions: boolean = false;
  // 是否显示最近活跃
  showRecentActive: boolean = true;
  // 点赞状态（内部管理）
  @State internalLikeCount: number = 0;
  @State internalLikedByMe: boolean = false;
  // 主营业务长文本标记（超过15字符切换为标签样式）
  @State businessScopeLong: boolean = false;
  // 常用机型长文本标记（超过12字符切换为标签样式）
  @State droneModelLong: boolean = false;

  // 微信点击回调
  onWechatClick?: (openid: string) => void;
  // 电话点击回调
  onCallClick?: (openid: string) => void;
  // 点赞状态变化回调（prevLikedByMe 为本次操作前的状态，便于页面判断是赞还是取消赞）
  onLikeChanged?: (likeCount: number, likedByMe: boolean, prevLikedByMe?: boolean) => void;
  // 在「我赞过」标签下点击取消时直接移除的回调
  onUnlikeInLikedTab?: () => void;

  // 全屏图片预览：@CustomDialog + 系统蒙层（不设 openAnimation/closeAnimation，用默认，
  // 蒙层淡入淡出与内容同一条时间线，跟共创榜单的头像弹窗完全一致）
  dialogController: CustomDialogController | null = null;

  openPreview(urls: string[], index: number) {
    this.dialogController = new CustomDialogController({
      builder: ImagePreviewDialog({
        imageUrls: urls,
        startIndex: index
      }),
      customStyle: true,
      // 系统蒙层设透明：整层黑底由组件自己画，才能和状态栏的压暗共用同一个 alpha
      maskColor: Color.Transparent,
      alignment: DialogAlignment.Center,
      autoCancel: false,
      // 弹窗自带开合动画关掉，避免和手动淡入淡出叠加
      openAnimation: { duration: 0 },
      closeAnimation: { duration: 0 }
    });
    this.dialogController.open();
  }

  aboutToAppear() {
    this.internalLikeCount = this.user.likeCount ?? 0;
    this.internalLikedByMe = this.user.likedByMe ?? false;
    // 计算长文本标记（主营业务>15字符，常用机型>12字符）
    const businessText = this.user.businessScopeText || '';
    const droneText = this.user.droneModel || '';
    this.businessScopeLong = businessText.length > 15;
    this.droneModelLong = droneText.length > 12;
  }

  aboutToReuse(params: Record<string, Object>) {
    const userParam = params['user'] as PilotCardData;
    if (userParam) {
      this.internalLikeCount = userParam.likeCount ?? 0;
      this.internalLikedByMe = userParam.likedByMe ?? false;
      // 计算长文本标记（主营业务>15字符，常用机型>12字符）
      const businessText = userParam.businessScopeText || '';
      const droneText = userParam.droneModel || '';
      this.businessScopeLong = businessText.length > 15;
      this.droneModelLong = droneText.length > 12;
    }
  }

  // LikeStore 版本变化：用最新点赞态直接刷新本卡片
  onLikeStoreVersionChanged(): void {
    const state = LikeStore.get(this.user.openid);
    if (state === undefined) {
      return;
    }
    if (this.internalLikedByMe === state.likedByMe && this.internalLikeCount === state.likeCount) {
      return;
    }
    // 内部状态与 user 一起改，避免下次点击时被 user 的旧值覆盖
    this.internalLikedByMe = state.likedByMe;
    this.internalLikeCount = state.likeCount;
    this.user.likedByMe = state.likedByMe;
    this.user.likeCount = state.likeCount;
    console.info('【点赞同步】卡片就地刷新: ' + this.user.openid + ' liked=' + state.likedByMe + ' count=' + state.likeCount);
  }

  isSquareTag(): boolean {
    const t = this.user.licenseType?.toLowerCase() || '';
    return t === '已审核' || t === 'cac';
  }

  // 执照可查看：已核验 + 有图片 + 飞手允许公开（接口未给 licensePublic 时按公开处理）
  private canViewLicense(): boolean {
    return this.user.licenseVerified === true && this.user.licenseUrl !== '' && this.user.licensePublic !== false;
  }

  private openLicense(): void {
    if (!this.canViewLicense()) {
      return;
    }
    console.info('【查看执照】打开预览:', this.user.openid);
    router.pushUrl({
      url: 'pages/LicensePreview',
      params: { url: this.user.licenseUrl, nickname: this.user.nickname }
    }).catch((e: Error) => {
      console.error('【查看执照】跳转失败:', JSON.stringify(e));
    });
  }

  // 飞手是否上传了坐标
  private hasLocation(): boolean {
    const lat = this.user.latitude ?? 0;
    const lng = this.user.longitude ?? 0;
    return lat !== 0 && lng !== 0;
  }

  // 用飞手地图展示该飞手位置（地图页以该坐标为中心，并自动弹出该飞手的卡片）
  private openPilotOnMap(): void {
    if (!this.hasLocation()) {
      promptAction.showToast({ message: '该用户暂无位置信息' });
      return;
    }
    const lat = this.user.latitude ?? 0;
    const lng = this.user.longitude ?? 0;
    console.info(`【飞手定位】打开地图: ${this.user.nickname} ${lat},${lng}`);
    router.pushUrl({
      url: 'pages/PilotMap',
      params: {
        targetLat: `${lat}`,
        targetLng: `${lng}`,
        openid: this.user.openid
      }
    }).catch((e: Error) => {
      console.error('【飞手定位】跳转失败:', JSON.stringify(e));
    });
  }

  async handleLikeClick() {
    // 同步 internal 状态与 user prop
    if (this.internalLikedByMe !== this.user.likedByMe || this.internalLikeCount !== this.user.likeCount) {
      this.internalLikedByMe = this.user.likedByMe ?? false;
      this.internalLikeCount = this.user.likeCount ?? 0;
    }

    try {
      vibrator.startVibration({ type: 'time', duration: 30 }, { usage: 'touch' });
    } catch (e) {}

    const token = AuthService.getAuthToken();
    if (!token) {
      promptAction.showToast({ message: '请先登录' });
      return;
    }

    const currentUser = AuthService.getCurrentUser();
    if (currentUser && currentUser.openId === this.user.openid) {
      promptAction.showToast({ message: '不能给自己点赞' });
      return;
    }

    const prevLiked = this.internalLikedByMe;
    const prevCount = this.internalLikeCount;
    const nextLiked = !prevLiked;
    const optimisticCount = Math.max(0, (prevCount ?? 0) + (nextLiked ? 1 : -1));

    this.internalLikedByMe = nextLiked;
    this.internalLikeCount = optimisticCount;

    if (!nextLiked && this.onUnlikeInLikedTab) {
      this.onUnlikeInLikedTab();
    }

    try {
      const res = nextLiked
        ? await likeProfile(this.user.openid, token)
        : await unlikeProfile(this.user.openid, token);

      this.internalLikedByMe = res.liked_by_me;
      if (!nextLiked && res.liked_by_me === false && res.like_count === prevCount) {
        this.internalLikeCount = optimisticCount;
      } else {
        this.internalLikeCount = res.like_count;
      }
      this.user.likeCount = this.internalLikeCount;
      this.user.likedByMe = res.liked_by_me;
      // 记录到跨页存档，列表页 onPageShow 时同步，避免返回上页还是旧状态
      LikeStore.record(this.user.openid, this.internalLikeCount, res.liked_by_me);
      this.onLikeChanged?.(res.like_count, res.liked_by_me, prevLiked);
    } catch (err) {
      this.internalLikedByMe = prevLiked;
      this.internalLikeCount = prevCount;
      console.error('【点赞失败】', JSON.stringify(err));
      promptAction.showToast({ message: '操作失败' });
    }
  }

  build() {
    Column() {
      // 头部：头像 + 昵称 + 星星
      Row() {
        Image(this.user.avatar || DEFAULT_AVATAR)
          .width(45)
          .height(45)
          .borderRadius(22.5)
          .backgroundColor($r('app.color.avatar_placeholder'))
          .onClick(() => {
            this.openPreview([this.user.avatar || DEFAULT_AVATAR], 0);
          })

        Column() {
          Text(this.user.nickname.length > 12 ? this.user.nickname.substring(0, 12) + '...' : this.user.nickname)
            .fontSize(15)
            .fontWeight(600)
            .fontColor($r('app.color.text_title'))
                        .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')

          if (this.user.userRole !== 'employer' && this.user.pilotCode || this.user.company || this.user.position) {
            Column() {
              if (this.user.userRole !== 'employer' && this.user.pilotCode) {
                Row() {
                  Image($r('app.media.icon_banner'))
                    .width(44)
                    .height(36)
                    .objectFit(ImageFit.Contain)
                    .margin({ right: 4 })
                  Text(this.user.pilotCode)
                    .fontSize(12)
                    .fontColor($r('app.color.text_body'))
                }
                .alignItems(VerticalAlign.Center)
              } else {
                if (this.user.company) {
                  Text(this.user.company)
                    .fontSize(12)
                    .fontColor($r('app.color.text_body'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .margin({ top: 3 })
                }
              }
              if (this.user.position) {
                Text(this.user.position)
                  .fontSize(12)
                  .fontColor($r('app.color.text_body'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .margin({ top: 3 })
              }
            }
            .alignItems(HorizontalAlign.Start)
            .margin({ bottom: -4 })
            .width('100%')
          }
        }
        .alignItems(HorizontalAlign.Start)
        .margin({ left: 14, bottom:1})
        .layoutWeight(1)

        Column() {
          Image(this.user.isNew ? $r('app.media.icon_star2') : $r('app.media.icon_star1'))
            .width(20)
            .height(20)
          Text(String(this.internalLikeCount))
            .fontSize(12)
            .fontColor($r('app.color.text_primary'))
            .fontWeight(FontWeight.Bold)
            .margin({ top: 8 })
            .visibility(this.internalLikeCount > 0 ? Visibility.Visible : Visibility.None)
        }
        .alignItems(HorizontalAlign.Center)
        .padding({ left: 12 })
        .margin({ left: 14, right: -2 })
        .onClick(() => this.handleLikeClick())
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Column()
        .width('100%')
        .border({
          width: { top: 0, right: 0, bottom: 1, left: 0 },
          color: $r('app.color.divider'),
          style: BorderStyle.Dashed
        })
        .margin({ top: 10, bottom: 10 })

      // 最近活跃
      if (this.showRecentActive) {
        Row() {
          Text('最近活跃')
            .fontSize(14)
            .fontColor($r('app.color.text_label'))
            .fontWeight(FontWeight.Medium)
          Text(this.user.recentActiveText || '--')
            .fontSize(14)
            .fontColor($r('app.color.text_primary'))
            .fontWeight(FontWeight.Medium)
        }
        .width('100%')
        .justifyContent(FlexAlign.SpaceBetween)
        .margin({ top: 9 })
      }

      // 认证状态
      if (this.user.licenseType || this.user.licenseStatus || this.canViewLicense()) {
        Row() {
          Text('认证状态')
            .fontSize(14)
            .fontColor($r('app.color.text_label'))
            .fontWeight(FontWeight.Medium)
          Row() {
            if (this.user.licenseType) {
              Text(this.user.licenseType.toUpperCase())
                .fontSize(10)
                .fontColor('#FFFFFF')
                .fontWeight(FontWeight.Bold)
                .backgroundColor(this.user.licenseType.toLowerCase() === 'utc' ? $r('app.color.primary_color') : $r('app.color.tag_cert_bg'))
                .borderRadius(this.isSquareTag() ? 0 : 2)
                .padding({ top: 3, bottom: 3, left: 6, right: 6 })
                .margin({ right: 8 })
            }
            if (this.canViewLicense()) {
              // 已核验且飞手允许公开：状态文字换成可点的「查看执照」（预览页本地加水印）
              Text('查看执照')
                .fontSize(14)
                .fontColor($r('app.color.text_primary'))
                .fontWeight(FontWeight.Medium)
                .onClick(() => this.openLicense())
            } else if (this.user.licenseStatus) {
              Text(this.user.licenseStatus)
                .fontSize(14)
                .fontColor($r('app.color.text_primary'))
                .fontWeight(FontWeight.Medium)
            }
          }
        }
        .width('100%')
        .justifyContent(FlexAlign.SpaceBetween)
        .margin({ top: 9 })
      }

      // 所在城市
      if (this.user.city) {
        Row() {
          Text('所在城市')
            .fontSize(14)
            .fontColor($r('app.color.text_label'))
            .fontWeight(FontWeight.Medium)
          Text(this.user.city)
            .fontSize(14)
            .fontColor($r('app.color.text_primary'))
            .fontWeight(FontWeight.Medium)
        }
        .width('100%')
        .justifyContent(FlexAlign.SpaceBetween)
        .margin({ top: 9 })
      }

      // 主营业务（长文本时切换为标签样式）
      if (this.user.businessScopeText) {
        if (this.businessScopeLong) {
          // 长文本模式：字段名与其他行同级，内容独占一张详情卡
          Column() {
            Text('主营业务')
              .fontSize(14)
              .fontColor($r('app.color.text_label'))
              .fontWeight(FontWeight.Medium)
              .width('100%')
              .textAlign(TextAlign.Start)
            Column() {
              Text(this.user.businessScopeText)
                .fontSize(14)
                .fontColor($r('app.color.text_primary'))
                .lineHeight(21)
                .width('100%')
                .textAlign(TextAlign.Start)
            }
            .width('100%')
            .backgroundColor($r('app.color.tag_bg'))
            .borderRadius(10)
            .padding({ left: 12, right: 12, top: 10, bottom: 10 })
            .margin({ top: 8 })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .margin({ top: 9 })
        } else {
          // 短文本模式：普通行布局
          Row() {
            Text('主营业务')
              .fontSize(14)
              .fontColor($r('app.color.text_label'))
              .fontWeight(FontWeight.Medium)
            Text(this.user.businessScopeText)
              .fontSize(14)
              .fontColor($r('app.color.text_primary'))
              .fontWeight(FontWeight.Medium)
          }
          .width('100%')
          .justifyContent(FlexAlign.SpaceBetween)
          .margin({ top: 9 })
        }
      }

      // 常用机型（长文本时切换为标签样式）
      if (this.user.droneModel && this.user.droneModel !== '--' && this.user.userRole !== 'employer') {
        if (this.droneModelLong) {
          // 长文本模式：字段名与其他行同级，内容独占一张详情卡
          Column() {
            Text('常用机型')
              .fontSize(14)
              .fontColor($r('app.color.text_label'))
              .fontWeight(FontWeight.Medium)
              .width('100%')
              .textAlign(TextAlign.Start)
            Column() {
              Text(this.user.droneModel)
                .fontSize(14)
                .fontColor($r('app.color.text_primary'))
                .lineHeight(21)
                .width('100%')
                .textAlign(TextAlign.Start)
            }
            .width('100%')
            .backgroundColor($r('app.color.tag_bg'))
            .borderRadius(10)
            .padding({ left: 12, right: 12, top: 10, bottom: 10 })
            .margin({ top: 8 })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .margin({ top: 9 })
        } else {
          // 短文本模式：普通行布局
          Row() {
            Text('常用机型')
              .fontSize(14)
              .fontColor($r('app.color.text_label'))
              .fontWeight(FontWeight.Medium)
            Text(this.user.droneModel)
              .fontSize(14)
              .fontColor($r('app.color.text_primary'))
              .fontWeight(FontWeight.Medium)
          }
          .width('100%')
          .justifyContent(FlexAlign.SpaceBetween)
          .margin({ top: 9 })
        }
      }

      // 作业数据（亩/千克）
      if (this.user.workMu != null || this.user.workKg != null) {
        Row() {
          Text('任务进度')
            .fontSize(14)
            .fontColor($r('app.color.text_label'))
            .fontWeight(FontWeight.Medium)
          Row() {
            if (this.user.workMu != null) {
              Text(this.user.workMu + '亩')
                .fontSize(14)
                .fontColor($r('app.color.text_primary'))
                .fontWeight(FontWeight.Medium)
            }
            if (this.user.workMu != null && this.user.workKg != null) {
              Text(' / ')
                .fontSize(14)
                .fontColor($r('app.color.text_secondary'))
            }
            if (this.user.workKg != null) {
              Text(this.user.workKg + '千克')
                .fontSize(14)
                .fontColor($r('app.color.text_primary'))
                .fontWeight(FontWeight.Medium)
            }
          }
        }
        .width('100%')
        .justifyContent(FlexAlign.SpaceBetween)
        .margin({ top: 9 })
      }

      // 机构认证
      if (this.user.institutionId) {
        Row() {
          Text('机构认证')
            .fontSize(14)
            .fontColor($r('app.color.text_label'))
            .fontWeight(FontWeight.Medium)
          Text('已认证')
            .fontSize(14)
            .fontColor($r('app.color.accent_green'))
            .fontWeight(FontWeight.Medium)
        }
        .width('100%')
        .justifyContent(FlexAlign.SpaceBetween)
        .margin({ top: 9 })
      }

      // 机型图片横滑
      if (this.user.droneImages && this.user.droneImages.length > 0) {
        Column() {
          Text('机型图片')
            .fontSize(14)
            .fontColor($r('app.color.text_label'))
            .fontWeight(FontWeight.Medium)
            .alignSelf(ItemAlign.Start)
            .margin({ top: 9 })
          Scroll() {
            Row() {
              ForEach(this.user.droneImages, (img: string, index: number) => {
                Image(img)
                  .width(80)
                  .height(80)
                  .borderRadius(6)
                  .objectFit(ImageFit.Cover)
                  .margin({ right: 8 })
                  .onClick(() => {
                    this.openPreview(this.user.droneImages, index);
                  })
              })
            }
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .margin({ top: 8 })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }

      // 底部操作区域
      if (this.showActions || this.showDistance) {
        Column()
          .width('100%')
          .border({
            width: { top: 0, right: 0, bottom: 1, left: 0 },
            color: $r('app.color.divider'),
            style: BorderStyle.Dashed
          })
          .margin({ top: 10 })

        Row() {
          Row() {
            if (this.showDistance && this.user.distanceText) {
              Text(this.user.distanceText)
                .fontSize(12)
                .fontColor('#FFFFFF')
                .backgroundColor(this.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT ? '#07c160' : 'rgba(0, 0, 0, 0.1)')
                .borderRadius(3)
                .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            }
            Blank()
            if (this.showActions) {
              if (this.hasLocation()) {
                Column() {
                  Image($r('app.media.icon_map_pin'))
                    .width(44)
                    .height(44)
                    .onClick(() => {
                      this.openPilotOnMap();
                    })
                }
                .alignItems(HorizontalAlign.Center)
                .margin({ left: 12 })
              }

              Column() {
                Image($r('app.media.iconwechat'))
                  .width(44)
                  .height(44)
                  .onClick(() => {
                    this.onWechatClick?.(this.user.openid);
                  })
              }
              .alignItems(HorizontalAlign.Center)
              .margin({ left: 12 })

              Column() {
                Image($r('app.media.icon_callu'))
                  .width(44)
                  .height(44)
                  .onClick(() => this.onCallClick?.(this.user.openid))
              }
              .alignItems(HorizontalAlign.Center)
              .margin({ left: 16 })
            }
          }
          .width('100%')
          .backgroundColor($r('app.color.card_bg_secondary'))
          .borderRadius(11)
          .padding({ left: 16, right: 16, top: 11, bottom: 11 })
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .margin({ top: 12 })
      }
    }
    .width('100%')
    .padding(22)
    .backgroundColor($r('app.color.card_bg'))
    .borderRadius(14)
    .margin({ bottom: 12 })
  }
}
