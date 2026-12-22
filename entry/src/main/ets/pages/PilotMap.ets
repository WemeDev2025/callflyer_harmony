import { MapComponent, mapCommon, map } from '@kit.MapKit';
import { AsyncCallback, BusinessError } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { drawing } from '@kit.ArkGraphics2D';
import { common2D } from '@kit.ArkGraphics2D';
import { image } from '@kit.ImageKit';
import { http } from '@kit.NetworkKit';
import router from '@ohos.router';
import window from '@ohos.window';
import { ConfigurationConstant } from '@kit.AbilityKit';
import { uiMaterial } from '@kit.ArkUI';
import call from '@ohos.telephony.call';
import pasteboard from '@ohos.pasteboard';
import promptAction from '@ohos.promptAction';
import { fetchNearbyPilots, fetchPilotContact, PilotContact, PilotItem } from '../service/ApiService';
import LocationService from '../service/LocationService';

const DEFAULT_LAT: number = 31.2304;
const DEFAULT_LNG: number = 121.4737;
// 单次最多铺的点位，避免一次性塞太多 marker 卡顿
const MAX_POINTS: number = 400;
// 内存池上限，超过就清理视口外的点
const PILOT_POOL_LIMIT: number = 1200;
// 头像 marker 的像素尺寸（越大越清晰，但更吃内存）
const AVATAR_SIZE: number = 104;
// 缩放上限：防止暴露飞手精确位置（对齐小程序端的 scale 10 限制）
const MAX_ZOOM: number = 10;
// 定位后的默认缩放（与视野习惯保持一致，实际受 MAX_ZOOM 限制）
const LOCATE_ZOOM: number = MAX_ZOOM;

@Entry
@Component
struct PilotMap {
  @State mapOptions: mapCommon.MapOptions = {
    position: {
      target: { latitude: DEFAULT_LAT, longitude: DEFAULT_LNG },
      zoom: MAX_ZOOM
    },
    maxZoom: MAX_ZOOM,
    myLocationControlsEnabled: false,
    zoomControlsEnabled: false,
    compassControlsEnabled: false,
    dayNightMode: mapCommon.DayNightMode.AUTO
  };
  @State selected: PilotItem | null = null;
  // 半模态卡片显隐
  @State sheetShow: boolean = false;
  // 卡片的联系方式（列表接口不带，点开卡片时按 openid 单独拉）
  @State contactPhone: string = '';
  @State contactWechat: string = '';
  @State contactLoading: boolean = false;
  @State loading: boolean = true;
  @State statusText: string = '正在定位…';
  // 首屏定位遮罩：定位回来再创建地图，避免先闪一下默认城市再漂移
  @State locating: boolean = true;
  // 地图组件是否已挂载（定位结果就绪后才创建，保证首帧就落在当前位置）
  @State mapMounted: boolean = false;
  // 地图是否已完成首帧加载（只有它变 true 才收起 loading 遮罩）
  @State mapLoaded: boolean = false;
  @State overlayText: string = '正在定位…';
  private locatingTimer: number = -1;
  private mapFallbackTimer: number = -1;
  private meMarker: map.Marker | null = null;
  // 正在退场（避免重复触发返回）
  private leaving: boolean = false;
  private meLat: number = 0;
  private meLng: number = 0;
  @State pilotCount: number = 0;
  // 沉浸模式下要避让的状态栏高度（vp）
  @State topInset: number = 0;
  // 当前设备是否支持沉浸光感材质（不支持就用实心卡片兜底）
  @State materialSupported: boolean = false;

  private mapController: map.MapComponentController | null = null;
  private eventManager: map.MapEventManager | null = null;
  private markers: Map<number, map.Marker> = new Map<number, map.Marker>();
  // 坐标 -> 飞手，用于 marker 点击反查
  private coordIndex: Map<string, PilotItem> = new Map<string, PilotItem>();
  // 头像 icon 按 URL 缓存，避免重复下载
  private avatarCache: Map<string, image.PixelMap> = new Map<string, image.PixelMap>();
  // 每次重绘自增，旧的异步头像任务靠它作废，避免重复/错位铺点
  private renderToken: number = 0;
  private pilots: Map<string, PilotItem> = new Map<string, PilotItem>();
  private lastKey: string = '';
  private loadTimer: number = -1;
  private movedByCode: boolean = false;
  private requesting: boolean = false;
  // 最近一次点中点位的时间，用于抑制紧接着的 mapClick 关卡片
  private lastItemTapAt: number = 0;
  private mapCallback: AsyncCallback<map.MapComponentController> =
    (err: BusinessError, controller: map.MapComponentController) => {
      this.onMapReady(err, controller);
    };

  aboutToAppear(): void {
    this.sheetShow = false;
    this.selected = null;
    this.applyImmersive();
    // 首屏用缓存/定位到的坐标初始化地图，拿不到就落在默认城市
    const context = getContext(this) as common.UIAbilityContext;
    this.locating = true;
    // 定位最多等 6 秒，超时就落到默认区域，不要一直转圈
    if (this.locatingTimer !== -1) {
      clearTimeout(this.locatingTimer);
    }
    this.locatingTimer = setTimeout(() => {
      this.locatingTimer = -1;
      if (this.locating) {
        this.locating = false;
        this.statusText = '未获取到定位，先展示默认区域';
        this.mountMap(DEFAULT_LAT, DEFAULT_LNG);
      }
    }, 6000) as number;
    LocationService.getCurrentLocation(context).then((loc) => {
      if (this.locatingTimer !== -1) {
        clearTimeout(this.locatingTimer);
        this.locatingTimer = -1;
      }
      this.locating = false;
      if (!loc) {
        this.statusText = '未获取到定位，先展示默认区域';
        this.mountMap(DEFAULT_LAT, DEFAULT_LNG);
        return;
      }
      this.mountMap(loc.latitude, loc.longitude);
    }).catch(() => {
      if (this.locatingTimer !== -1) {
        clearTimeout(this.locatingTimer);
        this.locatingTimer = -1;
      }
      this.locating = false;
      this.statusText = '未获取到定位，先展示默认区域';
      this.mountMap(DEFAULT_LAT, DEFAULT_LNG);
    });
  }

  onPageShow(): void {
    this.mapController?.show();
    // 从后台/其它页回来时窗口状态可能被重置，重新应用一次沉浸
    this.applyImmersive();
  }

  onPageHide(): void {
    this.mapController?.hide();
  }

  aboutToDisappear(): void {
    // 兜底：非返回键离场（如外部路由跳转）时也把窗口恢复
    if (!this.leaving) {
      this.restoreImmersive();
    }
    if (this.loadTimer !== -1) {
      clearTimeout(this.loadTimer);
    }
    if (this.locatingTimer !== -1) {
      clearTimeout(this.locatingTimer);
      this.locatingTimer = -1;
    }
    if (this.mapFallbackTimer !== -1) {
      clearTimeout(this.mapFallbackTimer);
      this.mapFallbackTimer = -1;
    }
    if (this.meMarker) {
      this.meMarker.remove();
      this.meMarker = null;
    }
    this.clearMarkers();
  }

  private onMapReady(err: BusinessError, controller: map.MapComponentController): void {
    if (err) {
      console.error('【飞手地图】地图初始化失败:', JSON.stringify(err));
      this.statusText = '地图加载失败';
      promptAction.showToast({ message: '地图加载失败，请退出重试' });
      return;
    }
    this.mapController = controller;
    this.eventManager = controller.getEventManager();
    this.eventManager.on('mapLoad', () => {
      // 首帧已出：先无动画把相机对到当前位置，再收掉 loading 遮罩
      if (this.meLat !== 0 || this.meLng !== 0) {
        this.movedByCode = true;
        controller.moveCamera(map.newLatLng({ latitude: this.meLat, longitude: this.meLng }, LOCATE_ZOOM));
        this.loadAround(this.meLat, this.meLng, true);
        this.placeMeMarker(this.meLat, this.meLng);
      } else {
        const target = controller.getCameraPosition().target;
        this.loadAround(target.latitude, target.longitude, true);
      }
      this.markMapLoaded();
    });
    this.eventManager.on('cameraIdle', () => {
      if (this.movedByCode) {
        this.movedByCode = false;
        return;
      }
      this.scheduleLoad();
    });
    this.eventManager.on('markerClick', (marker: map.Marker) => {
      this.onMarkerClick(marker);
    });
    this.eventManager.on('mapClick', () => {
      // Map Kit 的 mapClick 在点中点位后也会派发，且延迟不稳定（实测 0.5～4.8s），
      // 用它关卡片会把刚弹出的卡片莫名其妙消掉，所以这里只记日志，收卡走 ✕ 或点另一个点位
      console.info(`【飞手地图】mapClick，距上次点位点击 ${Date.now() - this.lastItemTapAt}ms`);
    });
  }

  // 当前系统是否深色（决定状态栏图标黑/白，地图本身由 Map Kit AUTO 跟随系统）
  private isSystemDark(): boolean {
    try {
      const cfg = (getContext(this) as common.UIAbilityContext).config;
      return cfg.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    } catch (e) {
      return false;
    }
  }

  // 全屏沉浸：地图铺到状态栏/导航栏下方，状态栏透明只留图标
  private applyImmersive(): void {
    this.applyImmersiveOnce();
    // 冷启动时主窗口可能还没就绪，稍后补一次（幂等）
    setTimeout(() => this.applyImmersiveOnce(), 300);
  }

  private applyImmersiveOnce(): void {
    try {
      this.materialSupported = uiMaterial.isImmersiveMaterialSupported();
      window.getLastWindow(getContext(this)).then((win: window.Window) => {
        win.setWindowLayoutFullScreen(true);
        const dark = this.isSystemDark();
        win.setWindowSystemBarProperties({
          statusBarColor: '#00000000',
          statusBarContentColor: dark ? '#FFFFFF' : '#14233a',
          navigationBarColor: '#00000000',
          navigationBarContentColor: dark ? '#FFFFFF' : '#14233a'
        });
        const area = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
        this.topInset = px2vp(area.topRect.height);
      }).catch(() => {
      });
    } catch (e) {
    }
  }

  // 退出沉浸：恢复成首页的非全屏形态（状态栏用页面底色，和 EntryAbility 里的默认值一致）
  private async restoreImmersive(): Promise<void> {
    try {
      const win = await window.getLastWindow(getContext(this));
      const dark = this.isSystemDark();
      await win.setWindowLayoutFullScreen(false);
      await win.setWindowSystemBarProperties({
        statusBarColor: dark ? '#121212' : '#E7F8FC',
        statusBarContentColor: dark ? '#FFFFFF' : '#14233a',
        navigationBarColor: '#00000000',
        navigationBarContentColor: dark ? '#FFFFFF' : '#14233a'
      });
    } catch (e) {
    }
  }

  // 返回首页前先把窗口恢复成非全屏再退栈，否则首页会先按全屏排版、窗口恢复后再缩回，看到内容高度跳一下
  onBackPress(): boolean {
    if (this.leaving) {
      return true;
    }
    this.leaving = true;
    console.info('【飞手地图】onBackPress：先恢复窗口再退栈');
    this.restoreImmersive().then(() => {
      console.info('【飞手地图】窗口已恢复，执行 router.back');
      router.back();
    }).catch(() => {
      router.back();
    });
    return true;
  }

  // 拖动/缩放停下来 400ms 后再拉数据，避免连续手势打多次请求
  private scheduleLoad(): void {
    if (this.loadTimer !== -1) {
      clearTimeout(this.loadTimer);
    }
    this.loadTimer = setTimeout(() => {
      this.loadTimer = -1;
      if (!this.mapController) {
        return;
      }
      const target = this.mapController.getCameraPosition().target;
      this.loadAround(target.latitude, target.longitude, false);
    }, 400);
  }

  // 视口对角线 1.5 倍作为加载半径，多留一屏缓冲，平移时不至于立刻空图
  private currentRadiusKm(): number {
    if (!this.mapController) {
      return 200;
    }
    const region = this.mapController.getProjection().getVisibleRegion();
    const bounds = region.bounds;
    const latSpan = Math.abs(bounds.northeast.latitude - bounds.southwest.latitude);
    const lngSpan = Math.abs(bounds.northeast.longitude - bounds.southwest.longitude);
    const centerLat = (bounds.northeast.latitude + bounds.southwest.latitude) / 2;
    const halfLatKm = latSpan / 2 * 111;
    const halfLngKm = lngSpan / 2 * 111 * Math.cos(centerLat * Math.PI / 180);
    const diagonal = Math.sqrt(halfLatKm * halfLatKm + halfLngKm * halfLngKm);
    return Math.min(3000, Math.max(20, Math.round(diagonal * 1.5)));
  }

  private async loadAround(lat: number, lng: number, force: boolean): Promise<void> {
    if (this.requesting) {
      return;
    }
    // 服务端 radius 单位是米，且要求 >= 1000
    const radiusMeters = Math.min(3000000, Math.max(1000, this.currentRadiusKm() * 1000));
    const key = `${lat.toFixed(1)},${lng.toFixed(1)},${Math.round(radiusMeters / 10000)}`;
    if (!force && key === this.lastKey) {
      return;
    }
    this.lastKey = key;
    this.requesting = true;
    this.loading = this.pilots.size === 0;
    if (this.loading) {
      this.statusText = '正在加载附近飞手…';
    }
    try {
      // 一屏最多铺 600 个点，按页增量拉，够用就停
      let page = 1;
      let fetched = 0;
      while (page <= 3) {
        const res = await fetchNearbyPilots(lat, lng, page, 200, radiusMeters);
        for (let i = 0; i < res.pilots.length; i++) {
          const p = res.pilots[i];
          if (p.latitude && p.longitude && !this.pilots.has(p.openid)) {
            this.pilots.set(p.openid, p);
            fetched++;
          }
        }
        if (!res.hasMore || fetched >= 600) {
          break;
        }
        page++;
      }
      console.info(`【飞手地图】拉取完成 累计=${this.pilots.size}`);
      this.prunePilots();
      await this.renderMarkers();
    } catch (e) {
      console.error('【飞手地图】拉取附近飞手失败:', JSON.stringify(e));
      this.statusText = '飞手数据加载失败';
      promptAction.showToast({ message: '飞手数据加载失败，请稍后重试' });
    } finally {
      this.loading = false;
      this.requesting = false;
    }
  }

  // 视口（外扩 10%）内的飞手，最多 MAX_POINTS 个
  private visiblePilots(): PilotItem[] {
    const result: PilotItem[] = [];
    const region = this.mapController?.getProjection().getVisibleRegion();
    if (!region) {
      for (const p of this.pilots.values()) {
        if (result.length >= MAX_POINTS) {
          break;
        }
        result.push(p);
      }
      return result;
    }
    const bounds = region.bounds;
    const latPad = Math.abs(bounds.northeast.latitude - bounds.southwest.latitude) * 0.1;
    const lngPad = Math.abs(bounds.northeast.longitude - bounds.southwest.longitude) * 0.1;
    const minLat = Math.min(bounds.northeast.latitude, bounds.southwest.latitude) - latPad;
    const maxLat = Math.max(bounds.northeast.latitude, bounds.southwest.latitude) + latPad;
    const minLng = Math.min(bounds.northeast.longitude, bounds.southwest.longitude) - lngPad;
    const maxLng = Math.max(bounds.northeast.longitude, bounds.southwest.longitude) + lngPad;
    for (const p of this.pilots.values()) {
      if (p.latitude < minLat || p.latitude > maxLat || p.longitude < minLng || p.longitude > maxLng) {
        continue;
      }
      result.push(p);
      if (result.length >= MAX_POINTS) {
        break;
      }
    }
    return result;
  }

  // 全景拖动时内存池会越来越大，超阈值就把视口外的清掉
  private prunePilots(): void {
    if (this.pilots.size <= PILOT_POOL_LIMIT) {
      return;
    }
    const region = this.mapController?.getProjection().getVisibleRegion();
    if (!region) {
      return;
    }
    const bounds = region.bounds;
    const latPad = Math.abs(bounds.northeast.latitude - bounds.southwest.latitude) * 0.5;
    const lngPad = Math.abs(bounds.northeast.longitude - bounds.southwest.longitude) * 0.5;
    const minLat = Math.min(bounds.northeast.latitude, bounds.southwest.latitude) - latPad;
    const maxLat = Math.max(bounds.northeast.latitude, bounds.southwest.latitude) + latPad;
    const minLng = Math.min(bounds.northeast.longitude, bounds.southwest.longitude) - lngPad;
    const maxLng = Math.max(bounds.northeast.longitude, bounds.southwest.longitude) + lngPad;
    const keep: PilotItem[] = [];
    for (const p of this.pilots.values()) {
      if (p.latitude >= minLat && p.latitude <= maxLat && p.longitude >= minLng && p.longitude <= maxLng) {
        keep.push(p);
      }
    }
    this.pilots.clear();
    for (let i = 0; i < keep.length; i++) {
      this.pilots.set(keep[i].openid, keep[i]);
    }
    console.info(`【飞手地图】清理池外点位，保留=${this.pilots.size}`);
  }

  // 不做数字聚合：每个飞手一个点，图标就是头像；头像没就绪前不铺蓝点占位
  private async renderMarkers(): Promise<void> {
    if (!this.mapController) {
      return;
    }
    this.clearMarkers();
    this.renderToken++;
    const token = this.renderToken;
    // 只铺当前视口内的飞手，池子里其他城市的点不渲染
    const all = this.visiblePilots();
    this.pilotCount = all.length;
    if (all.length === 0) {
      this.statusText = '附近暂无飞手，拖动地图再试试';
      return;
    }
    this.statusText = '';
    const list = all.slice(0, MAX_POINTS);
    // 头像要联网取，按批并发，取到一个铺一个
    const batch = 8;
    for (let start = 0; start < list.length; start += batch) {
      if (this.renderToken !== token) {
        return;
      }
      const end = Math.min(list.length, start + batch);
      const tasks: Promise<void>[] = [];
      for (let i = start; i < end; i++) {
        tasks.push(this.loadAvatarAndAdd(list[i], i, token));
      }
      await Promise.all(tasks);
    }
    console.info(`【飞手地图】已铺头像点位=${this.markers.size}`);
  }

  private async loadAvatarAndAdd(pilot: PilotItem, index: number, token: number): Promise<void> {
    const cached = this.avatarCache.get(this.avatarKey(pilot));
    if (cached) {
      await this.addOneMarker(pilot, cached, index, token);
      return;
    }
    const url = pilot.avatar;
    if (!url || !url.startsWith('http')) {
      return;
    }
    const icon = await this.loadAvatarIcon(url);
    if (!icon || this.renderToken !== token) {
      return;
    }
    await this.addOneMarker(pilot, icon, index, token);
  }

  private async addOneMarker(pilot: PilotItem, icon: image.PixelMap, index: number,
    token: number): Promise<void> {
    if (!this.mapController || this.renderToken !== token) {
      return;
    }
    try {
      const marker = await this.mapController.addMarker({
        position: { latitude: pilot.latitude, longitude: pilot.longitude },
        icon: icon,
        clickable: true,
        zIndex: 1
      });
      if (this.renderToken !== token) {
        marker.remove();
        return;
      }
      this.markers.set(index, marker);
      this.coordIndex.set(this.coordKey(pilot.latitude, pilot.longitude), pilot);
    } catch (e) {
      console.error('【飞手地图】添加点位失败:', JSON.stringify(e));
    }
  }

  private avatarKey(pilot: PilotItem): string {
    return pilot.avatar ?? '';
  }

  private coordKey(lat: number, lng: number): string {
    return `${lat.toFixed(5)},${lng.toFixed(5)}`;
  }

  // 下载头像并画成白边圆形图标，结果按 URL 缓存
  private async loadAvatarIcon(url: string): Promise<image.PixelMap | null> {
    const cached = this.avatarCache.get(url);
    if (cached) {
      return cached;
    }
    try {
      const request = http.createHttp();
      const resp = await request.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 8000,
        readTimeout: 10000
      });
      request.destroy();
      if (resp.responseCode !== 200 || (resp.result as ArrayBuffer).byteLength === 0) {
        return null;
      }
      const source = image.createImageSource(resp.result as ArrayBuffer);
      const size = AVATAR_SIZE;
      const raw = await source.createPixelMap({ desiredSize: { width: size, height: size } });
      const icon = await this.drawRoundAvatar(raw, size);
      this.avatarCache.set(url, icon);
      return icon;
    } catch (e) {
      console.info('【飞手地图】头像下载失败:', JSON.stringify(e));
      return null;
    }
  }

  private async drawRoundAvatar(raw: image.PixelMap, size: number): Promise<image.PixelMap> {
    // 四周留一点边，用来放一层极淡的投影，让头像不至于"贴"在地图上
    const pad = Math.max(4, Math.round(size * 0.055));
    const canvasSize = size + pad * 2;
    const options: image.InitializationOptions = {
      size: { width: canvasSize, height: canvasSize },
      pixelFormat: image.PixelMapFormat.RGBA_8888,
      editable: true
    };
    const out = await image.createPixelMap(new ArrayBuffer(canvasSize * canvasSize * 4), options);
    const canvas = new drawing.Canvas(out);
    const center = canvasSize / 2;
    const radius = size / 2 - 1;
    // 极淡投影：由外向内叠若干层同心圆，越靠外越淡，内部会被头像完全盖住
    const brush = new drawing.Brush();
    brush.setColor(12, 0, 0, 0);
    canvas.attachBrush(brush);
    for (let i = pad; i >= 1; i--) {
      canvas.drawCircle(center, center, radius + i);
    }
    canvas.detachBrush();
    // 白色描边圈：先铺一个白色实心圆，头像缩进 stroke 画在内部，形成白环
    const stroke = Math.max(3, Math.round(size * 0.05));
    brush.setColor(255, 255, 255, 255);
    canvas.attachBrush(brush);
    canvas.drawCircle(center, center, radius);
    canvas.detachBrush();
    // 圆形裁剪画头像
    const inner = radius - stroke;
    const path = new drawing.Path();
    path.addCircle(center, center, inner);
    canvas.clipPath(path, drawing.ClipOp.INTERSECT, true);
    const dst: common2D.Rect = {
      left: center - inner,
      top: center - inner,
      right: center + inner,
      bottom: center + inner
    };
    canvas.drawImageRect(raw, dst);
    return out;
  }

  private clearMarkers(): void {
    this.markers.forEach((m: map.Marker) => {
      m.remove();
    });
    this.markers.clear();
    this.coordIndex.clear();
  }

  private onMarkerClick(marker: map.Marker): void {
    const pos = marker.getPosition();
    const pilot = this.coordIndex.get(this.coordKey(pos.latitude, pos.longitude));
    if (pilot) {
      this.selected = pilot;
      this.sheetShow = true;
      this.contactPhone = pilot.phone;
      this.contactWechat = pilot.wechatId;
      console.info(`【飞手地图】点击头像弹出卡片：${pilot.nickname}`);
      this.prefetchContact(pilot);
    } else {
      console.info('【飞手地图】点击点位未匹配到飞手');
    }
  }

  // 用定位结果创建地图：把相机初始目标直接写进 mapOptions，首帧就落在当前位置，不做漂移动画
  private mountMap(lat: number, lng: number): void {
    this.meLat = lat;
    this.meLng = lng;
    this.overlayText = '正在加载地图…';
    this.mapOptions = {
      position: {
        target: { latitude: lat, longitude: lng },
        zoom: LOCATE_ZOOM
      },
      maxZoom: MAX_ZOOM,
      myLocationControlsEnabled: false,
      zoomControlsEnabled: false,
      compassControlsEnabled: false,
      dayNightMode: mapCommon.DayNightMode.AUTO
    };
    if (this.mapMounted) {
      // 已挂载（如重试定位）：直接无动画对准
      this.applyMyLocation(lat, lng, false);
      return;
    }
    this.mapMounted = true;
    // 地图首帧迟迟不来时兜底收遮罩，别一直转圈
    if (this.mapFallbackTimer !== -1) {
      clearTimeout(this.mapFallbackTimer);
    }
    this.mapFallbackTimer = setTimeout(() => {
      this.mapFallbackTimer = -1;
      this.markMapLoaded();
    }, 8000) as number;
  }

  private markMapLoaded(): void {
    if (this.mapFallbackTimer !== -1) {
      clearTimeout(this.mapFallbackTimer);
      this.mapFallbackTimer = -1;
    }
    this.mapLoaded = true;
  }

  // 定位后对准当前位置：首次进入无动画（地图本来就在这），手动重定位才用动画
  private applyMyLocation(lat: number, lng: number, animate: boolean = false): void {
    this.meLat = lat;
    this.meLng = lng;
    this.statusText = '';
    if (!this.mapController) {
      return;
    }
    this.movedByCode = true;
    if (animate) {
      this.mapController.animateCamera(map.newLatLng({ latitude: lat, longitude: lng }, LOCATE_ZOOM), 400);
    } else {
      this.mapController.moveCamera(map.newLatLng({ latitude: lat, longitude: lng }, LOCATE_ZOOM));
    }
    this.loadAround(lat, lng, true);
    this.placeMeMarker(lat, lng);
  }

  private async placeMeMarker(lat: number, lng: number): Promise<void> {
    if (!this.mapController) {
      return;
    }
    try {
      if (this.meMarker) {
        this.meMarker.remove();
        this.meMarker = null;
      }
      const icon = await this.drawMeIcon(60);
      if (!this.mapController) {
        return;
      }
      this.meMarker = await this.mapController.addMarker({
        position: { latitude: lat, longitude: lng },
        icon: icon,
        clickable: false,
        zIndex: 0
      });
    } catch (e) {
      console.info('【飞手地图】我的位置点位失败:', JSON.stringify(e));
    }
  }

  // 画"我的位置"圆点：淡蓝光晕 + 白环 + 蓝心
  private async drawMeIcon(size: number): Promise<image.PixelMap> {
    const options: image.InitializationOptions = {
      size: { width: size, height: size },
      pixelFormat: image.PixelMapFormat.RGBA_8888,
      editable: true
    };
    const out = await image.createPixelMap(new ArrayBuffer(size * size * 4), options);
    const canvas = new drawing.Canvas(out);
    const center = size / 2;
    const brush = new drawing.Brush();
    brush.setColor(48, 46, 124, 246);
    canvas.attachBrush(brush);
    canvas.drawCircle(center, center, size * 0.46);
    canvas.detachBrush();
    brush.setColor(255, 255, 255, 255);
    canvas.attachBrush(brush);
    canvas.drawCircle(center, center, size * 0.30);
    canvas.detachBrush();
    brush.setColor(255, 46, 124, 246);
    canvas.attachBrush(brush);
    canvas.drawCircle(center, center, size * 0.21);
    canvas.detachBrush();
    return out;
  }

  private recenter(): void {
    if (!this.mapController) {
      return;
    }
    const context = getContext(this) as common.UIAbilityContext;
    LocationService.getCurrentLocation(context).then((loc) => {
      if (!loc) {
        promptAction.showToast({ message: '未获取到定位' });
        return;
      }
      this.applyMyLocation(loc.latitude, loc.longitude, true);
    });
  }

  // 列表接口不带联系方式，需要按 openid 单独拉一次（对齐小程序的 /api/profiles/:id/contact）
  private async resolveContact(pilot: PilotItem): Promise<PilotContact> {
    let phone = pilot.phone;
    let wechatId = pilot.wechatId;
    if ((phone === '' || wechatId === '') && pilot.openid !== '') {
      try {
        const token = AppStorage.get<string>('authToken') ?? '';
        const contact = await fetchPilotContact(pilot.openid, token);
        if (phone === '') {
          phone = contact.phone;
        }
        if (wechatId === '') {
          wechatId = contact.wechatId;
        }
      } catch (e) {
        console.info('【飞手地图】联系方式接口失败:', JSON.stringify(e));
      }
    }
    const result: PilotContact = { phone: phone, wechatId: wechatId };
    return result;
  }

  // 卡片弹出后立刻按 openid 拉联系方式，避免用户点了按钮才等接口
  private async prefetchContact(pilot: PilotItem): Promise<void> {
    this.contactLoading = true;
    const openid = pilot.openid;
    const contact = await this.resolveContact(pilot);
    if (this.selected == null || this.selected.openid !== openid) {
      return;
    }
    this.contactPhone = contact.phone;
    this.contactWechat = contact.wechatId;
    this.contactLoading = false;
    console.info(`【飞手地图】联系方式 phone=${contact.phone ? '有' : '无'} wechat=${contact.wechatId ? '有' : '无'}`);
  }

  private async copyWechat(): Promise<void> {
    console.info('【飞手地图】点击微信按钮');
    const pilot = this.selected;
    if (!pilot) {
      return;
    }
    if (this.contactWechat === '' && this.contactLoading) {
      promptAction.showToast({ message: '正在获取联系方式…' });
      return;
    }
    let wechat = this.contactWechat;
    if (wechat === '') {
      const contact = await this.resolveContact(pilot);
      wechat = contact.wechatId;
      this.contactWechat = wechat;
    }
    if (wechat === '') {
      promptAction.showToast({ message: '暂无微信号' });
      return;
    }
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, wechat);
    pasteboard.getSystemPasteboard().setData(data).then(() => {
      promptAction.showToast({ message: '微信号已复制' });
    });
    console.info(`【飞手地图】复制微信号：${pilot.nickname}`);
  }

  private async dialPhone(): Promise<void> {
    console.info('【飞手地图】点击电话按钮');
    const pilot = this.selected;
    if (!pilot) {
      return;
    }
    if (this.contactPhone === '' && this.contactLoading) {
      promptAction.showToast({ message: '正在获取联系方式…' });
      return;
    }
    let phone = this.contactPhone;
    if (phone === '') {
      const contact = await this.resolveContact(pilot);
      phone = contact.phone;
      this.contactPhone = phone;
    }
    if (phone === '') {
      promptAction.showToast({ message: '暂无电话' });
      return;
    }
    try {
      call.makeCall(phone, (err: BusinessError) => {
        if (err) {
          promptAction.showToast({ message: '拨号失败' });
        }
      });
    } catch (e) {
      promptAction.showToast({ message: '拨号失败' });
    }
  }

  @Builder
  InfoRow(label: string, value: string) {
    Row() {
      Text(label)
        .fontSize(14)
        .fontColor($r('app.color.text_sheet_meta'))
        .width(72)
      Text(value === '' ? '--' : value)
        .fontSize(14)
        .fontColor($r('app.color.text_title'))
        .layoutWeight(1)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .margin({ top: 14 })
  }

  @Builder
  PilotSheet() {
    Column() {
      if (this.selected != null) {
        // 头部：头像 + 昵称 + 城市/距离
        Row() {
          Image(this.selected.avatar)
            .width(52)
            .height(52)
            .borderRadius(26)
            .objectFit(ImageFit.Cover)
          Column() {
            Text(this.selected.nickname)
              .fontSize(16)
              .fontWeight(600)
              .fontColor($r('app.color.text_title'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')

            Row() {
              Text(this.selected.city)
                .fontSize(12)
                .fontColor($r('app.color.text_sheet_meta'))
              if (this.selected.distanceText) {
                Text('·')
                  .fontSize(12)
                  .fontColor($r('app.color.text_sheet_meta'))
                  .margin({ left: 4, right: 4 })
                Text(this.selected.distanceText)
                  .fontSize(12)
                  .fontColor($r('app.color.text_sheet_meta'))
              }
              Text('·')
                .fontSize(12)
                .fontColor($r('app.color.text_sheet_meta'))
                .margin({ left: 4, right: 4 })
              Text('最近活跃 ' + this.selected.recentActiveText)
                .fontSize(12)
                .fontColor($r('app.color.text_sheet_meta'))
            }
            .width('100%')
            .margin({ top: 4 })
          }
          .alignItems(HorizontalAlign.Start)
          .justifyContent(FlexAlign.Center)
          .height(52)
          .layoutWeight(1)
          .margin({ left: 12 })

        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .margin({ top: 8 })

        this.InfoRow('认证状态', this.selected.licenseStatus)
        this.InfoRow('主营业务', this.selected.businessScopeText)
        this.InfoRow('常用机型', this.selected.droneModel === '--' ? '' : this.selected.droneModel)

        Row() {
          Row() {
            Text('微信')
              .fontSize(14)
              .fontColor($r('app.color.text_primary'))
          }
          .layoutWeight(1)
          .height(42)
          .justifyContent(FlexAlign.Center)
          .backgroundColor($r('app.color.tag_bg'))
          .borderRadius(12)
          .onClick(() => this.copyWechat())

          Row() {
            Text('电话')
              .fontSize(14)
              .fontColor($r('app.color.text_primary'))
          }
          .layoutWeight(1)
          .height(42)
          .justifyContent(FlexAlign.Center)
          .backgroundColor($r('app.color.tag_bg'))
          .borderRadius(12)
          .margin({ left: 10 })
          .onClick(() => this.dialPhone())
        }
        .width('100%')
        .margin({ top: 24 })
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 0, bottom: 24 })
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      // 定位结果就绪后才创建地图，首帧直接落在当前位置，不再从默认城市漂移
      if (this.mapMounted) {
        MapComponent({ mapOptions: this.mapOptions, mapCallback: this.mapCallback })
          .width('100%')
          .height('100%')
          .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      }

      // 首屏遮罩：定位 + 地图首帧都好了才露出地图，直接停在"我的位置"
      if (!this.mapLoaded) {
        Column() {
          LoadingProgress()
            .width(36)
            .height(36)
            .color('#2E7CF6')
          Text(this.overlayText)
            .fontSize(13)
            .fontColor($r('app.color.text_sheet_meta'))
            .margin({ top: 12 })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .backgroundColor($r('app.color.page_bg'))
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
        .hitTestBehavior(HitTestMode.Block)
      }

      // 回到我的位置：系统符号 + 沉浸光感材质（不支持材质时退回实心卡片，保证可见）
      Row() {
        SymbolGlyph($r('sys.symbol.scope'))
          .fontSize(20)
          .fontColor([$r('app.color.text_title')])
      }
      .width(44)
      .height(44)
      .justifyContent(FlexAlign.Center)
      .borderRadius(22)
      // 浮层里 systemMaterial 不生效（沉浸光感只作用于 Navigation 标题栏 / TabBar），
      // 这里用系统背景模糊 + 半透明白 + 细高光边，视觉等同沉浸光感按钮
      .backgroundBlurStyle(BlurStyle.Thin, {
        colorMode: ThemeColorMode.SYSTEM,
        adaptiveColor: AdaptiveColor.AVERAGE,
        scale: 1
      })
      .backgroundColor('#33FFFFFF')
      .border({ width: 1, color: '#4DFFFFFF' })
      .shadow({ radius: 10, color: '#1A000000', offsetY: 2 })
      .position({ right: 16, bottom: 40 })
      .onClick(() => this.recenter())

    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_bg'))
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    // 飞手信息用系统半模态承载，蒙层/进出场动画全部交给系统，配合沉浸光感材质
    .bindSheet($$this.sheetShow, this.PilotSheet(), {
      height: SheetSize.FIT_CONTENT,
      preferType: SheetType.BOTTOM,
      // 系统标题栏（自带沉浸光效），左侧标题、右侧关闭
      title: { title: '飞手信息' },
      showClose: true,
      dragBar: false,
      backgroundColor: Color.Transparent,
      systemMaterial: new uiMaterial.ImmersiveMaterial(),
      maskColor: '#26000000',
      onDisappear: () => {
        this.sheetShow = false;
        this.selected = null;
      }
    })
  }
}
