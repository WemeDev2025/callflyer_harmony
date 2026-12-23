import router from '@ohos.router';
import http from '@ohos.net.http';
import promptAction from '@ohos.promptAction';
import window from '@ohos.window';
import { image } from '@kit.ImageKit';
import { ConfigurationConstant } from '@kit.AbilityKit';

/**
 * 飞手执照预览（对齐小程序 subpkg/tools/pages/license-preview）。
 *
 * 合规要求：原图不能直接展示/外传，本地先下载再用 Canvas 合成——
 * 图片区域内铺 -30° 平铺水印「呼叫飞手专用」+ 一层极淡压暗，底部标注
 * 「CAAC 二维码仅在呼叫飞手后台验证时可用」，屏上看到的就是带水印的成品。
 */
const PAGE_PADDING: number = 20;

@Entry
@Component
struct LicensePreview {
  @State titleText: string = '飞手执照';
  @State isDark: boolean = false;
  @State loading: boolean = true;
  @State failed: boolean = false;
  @State hintText: string = '加载中…';
  private licenseUrl: string = '';
  private pixelMap: image.PixelMap | null = null;
  private imgPixelW: number = 0;
  private imgPixelH: number = 0;
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  private redrawTimer: number = -1;

  aboutToAppear(): void {
    this.isDark = this.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    try {
      const win = window.getLastWindow(getContext(this));
      win.then((w) => {
        w.setWindowSystemBarProperties({
          statusBarColor: this.isDark ? '#121212' : '#E7F8FC',
          statusBarContentColor: this.isDark ? '#E5FFFFFF' : '#E5020202'
        });
      }).catch(() => {});
    } catch (e) {
    }

    const params = router.getParams() as Record<string, string>;
    let raw = '';
    let nickname = '';
    if (params) {
      raw = params['url'] || '';
      nickname = params['nickname'] || '';
    }
    if (raw === '') {
      this.loading = false;
      this.failed = true;
      this.hintText = '执照地址无效';
      return;
    }
    // 兼容小程序那边传过来的 encodeURIComponent 过的地址
    try {
      this.licenseUrl = decodeURIComponent(raw);
    } catch (e) {
      this.licenseUrl = raw;
    }
    if (nickname !== '') {
      this.titleText = nickname;
    }
    this.loadLicenseImage(this.licenseUrl);
  }

  aboutToDisappear(): void {
    if (this.redrawTimer !== -1) {
      clearTimeout(this.redrawTimer);
      this.redrawTimer = -1;
    }
    this.releasePixelMap();
  }

  private releasePixelMap(): void {
    if (this.pixelMap !== null) {
      this.pixelMap.release();
      this.pixelMap = null;
    }
  }

  @StorageLink('colorMode') @Watch('onColorModeChange') colorMode: ConfigurationConstant.ColorMode =
    ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  onColorModeChange(): void {
    this.isDark = this.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    this.scheduleDraw();
  }

  // 下载原图 → 解码成 PixelMap（只在本地内存里，不落盘）
  private async loadLicenseImage(url: string): Promise<void> {
    const httpRequest = http.createHttp();
    try {
      const response = await httpRequest.request(url, {
        method: http.RequestMethod.GET,
        connectTimeout: 15000,
        readTimeout: 20000,
        expectDataType: http.HttpDataType.ARRAY_BUFFER
      });
      if (response.responseCode !== 200 || response.result === undefined) {
        throw new Error('HTTP ' + response.responseCode);
      }
      const buffer = response.result as ArrayBuffer;
      const source = image.createImageSource(buffer);
      const info = await source.getImageInfo();
      this.imgPixelW = info.size.width;
      this.imgPixelH = info.size.height;
      this.releasePixelMap();
      this.pixelMap = await source.createPixelMap();
      source.release();
      this.loading = false;
      this.failed = false;
      this.scheduleDraw();
      console.info(`【执照预览】图片就绪 ${this.imgPixelW}x${this.imgPixelH}`);
    } catch (err) {
      console.error('【执照预览】下载/解码失败:', JSON.stringify(err));
      this.loading = false;
      this.failed = true;
      this.hintText = '执照加载失败';
      promptAction.showToast({ message: '执照加载失败' });
    } finally {
      httpRequest.destroy();
    }
  }

  private scheduleDraw(): void {
    if (this.redrawTimer !== -1) {
      clearTimeout(this.redrawTimer);
    }
    this.redrawTimer = setTimeout(() => {
      this.redrawTimer = -1;
      this.draw();
    }, 40) as number;
  }

  // 画布：背景 + 居中图片 + 底部说明 + 水印
  private draw(): void {
    const c = this.ctx;
    const w = c.width;
    const h = c.height;
    if (w <= 0 || h <= 0) {
      return;
    }
    c.clearRect(0, 0, w, h);
    c.fillStyle = this.isDark ? '#0F1216' : '#E7F8FC';
    c.fillRect(0, 0, w, h);

    const pm = this.pixelMap;
    if (pm === null || this.imgPixelW <= 0 || this.imgPixelH <= 0) {
      return;
    }

    // 保持比例，最大铺满画布（给底部说明文字留一点空间）
    const maxW = w - PAGE_PADDING * 2;
    const maxH = h - PAGE_PADDING * 2 - 40;
    const scale = Math.min(Math.min(maxW / this.imgPixelW, maxH / this.imgPixelH), 1);
    const drawW = this.imgPixelW * scale;
    const drawH = this.imgPixelH * scale;
    const x = (w - drawW) / 2;
    const y = (h - drawH) / 2 - 16;

    c.drawImage(pm, x, y, drawW, drawH);

    // 底部说明（小程序原话）
    const fontSize = Math.max(11, Math.round(12));
    c.font = `${fontSize}vp sans-serif`;
    c.fillStyle = '#888888';
    c.textAlign = 'center';
    c.textBaseline = 'top';
    c.fillText('CAAC 二维码仅在呼叫飞手后台验证时可用', w / 2, y + drawH + 12);

    this.drawWatermark(c, x, y, drawW, drawH);
  }

  // 图片区域内的水印：极淡压暗 + -30° 平铺「呼叫飞手专用」
  private drawWatermark(c: CanvasRenderingContext2D, x: number, y: number, width: number, height: number): void {
    c.save();
    c.beginPath();
    c.rect(x, y, width, height);
    c.clip();

    // 1. 极淡压暗，降低截图直出的可用性
    c.fillStyle = 'rgba(0, 0, 0, 0.05)';
    c.fillRect(x, y, width, height);

    // 2. 平铺水印，错行排布，铺满旋转后的覆盖范围
    const text = '呼叫飞手专用';
    const wmSize = Math.max(10, Math.min(width, height) * 0.05);
    c.font = `${wmSize}vp sans-serif`;
    c.fillStyle = 'rgba(0, 0, 0, 0.07)';
    c.textAlign = 'center';
    c.textBaseline = 'middle';

    const centerX = x + width / 2;
    const centerY = y + height / 2;
    c.translate(centerX, centerY);
    c.rotate(-30 * Math.PI / 180);

    const gapX = wmSize * 10;
    const gapY = wmSize * 5;
    const diagonal = Math.sqrt(width * width + height * height);
    const startX = -diagonal / 2;
    const startY = -diagonal / 2;
    const endX = diagonal / 2;
    const endY = diagonal / 2;

    let row = 0;
    for (let posY = startY; posY < endY; posY += gapY) {
      const offsetX = row % 2 === 0 ? 0 : gapX / 2;
      for (let posX = startX; posX < endX; posX += gapX) {
        c.fillText(text, posX + offsetX, posY);
      }
      row++;
    }

    c.restore();
  }

  build() {
    Column() {
      // 顶部返回栏
      Row() {
        Row() {
          SymbolGlyph($r('sys.symbol.chevron_left'))
            .fontSize(22)
            .fontColor([$r('app.color.text_title')])
        }
        .width(40)
        .height(40)
        .justifyContent(FlexAlign.Center)
        .onClick(() => {
          router.back();
        })

        Text(this.titleText)
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_title'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
          .margin({ left: 4 })
      }
      .width('100%')
      .height(52)
      .padding({ left: 12, right: 16 })
      .alignItems(VerticalAlign.Center)

      Stack({ alignContent: Alignment.Center }) {
        Canvas(this.ctx)
          .width('100%')
          .height('100%')
          .onReady(() => {
            this.scheduleDraw();
          })
          .onAreaChange((oldValue: Area, newValue: Area) => {
            // 旋转/分屏后按新尺寸重画（宽高直接从 context 读）
            this.scheduleDraw();
          })

        if (this.loading) {
          Column() {
            LoadingProgress()
              .width(32)
              .height(32)
              .color($r('app.color.primary_color'))
            Text(this.hintText)
              .fontSize(13)
              .fontColor($r('app.color.text_secondary'))
              .margin({ top: 10 })
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
          .hitTestBehavior(HitTestMode.Block)
        } else if (this.failed) {
          Column() {
            SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
              .fontSize(34)
              .fontColor([$r('app.color.text_secondary')])
            Text(this.hintText)
              .fontSize(13)
              .fontColor($r('app.color.text_secondary'))
              .margin({ top: 10 })
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
        }
      }
      .width('100%')
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_bg'))
  }
}
