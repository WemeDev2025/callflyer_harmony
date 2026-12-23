import call from '@ohos.telephony.call';
import pasteboard from '@ohos.pasteboard';
import promptAction from '@ohos.promptAction';
import { BusinessError } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { fetchPilotContact, PilotContact, PilotItem } from '../service/ApiService';
import AuthService from '../service/AuthService';
import LocationService from '../service/LocationService';

/**
 * 半模态里的飞手信息卡（飞手地图 / 首页激励卡共用一套）。
 * 只负责内容：头像+昵称+城市/距离/最近活跃、认证状态/主营业务/常用机型、微信/电话按钮。
 * 外层的系统半模态（标题栏、沉浸光感、关闭按钮）由宿主页面用 bindSheet 提供。
 */
@Component
export struct PilotInfoSheet {
  // 要展示的飞手（列表接口不带联系方式，组件内部按 openid 再拉一次）
  pilot: PilotItem | null = null;
  // 电话/微信就绪后通知宿主（可选）
  onContactLoaded?: (phone: string, wechat: string) => void;

  @State contactPhone: string = '';
  @State contactWechat: string = '';
  @State contactLoading: boolean = false;
  // 我 → 这位飞手的直线距离（列表给的 distanceText 是相对地图中心的，从卡片定位进来时恒为 0）
  @State selfDistance: string = '';

  aboutToAppear(): void {
    const pilot = this.pilot;
    if (pilot === null) {
      return;
    }
    this.contactPhone = pilot.phone;
    this.contactWechat = pilot.wechatId;
    // 卡片弹出后立刻算距离、拉联系方式，避免用户看到时还在跳
    this.computeSelfDistance(pilot);
    this.prefetchContact(pilot);
  }

  // 列表接口不带联系方式，需要按 openid 单独拉一次（对齐小程序的 /api/profiles/:id/contact）
  private async resolveContact(pilot: PilotItem): Promise<PilotContact> {
    let phone = pilot.phone;
    let wechatId = pilot.wechatId;
    if ((phone === '' || wechatId === '') && pilot.openid !== '') {
      try {
        const token = AuthService.getAuthToken() ?? '';
        const contact = await fetchPilotContact(pilot.openid, token);
        if (phone === '') {
          phone = contact.phone;
        }
        if (wechatId === '') {
          wechatId = contact.wechatId;
        }
      } catch (e) {
        console.info('【飞手信息卡】联系方式接口失败:', JSON.stringify(e));
      }
    }
    const result: PilotContact = { phone: phone, wechatId: wechatId };
    return result;
  }

  // 用本机定位和飞手坐标算直线距离，替换列表里那个相对地图中心的 distanceText
  private computeSelfDistance(pilot: PilotItem): void {
    const lat = pilot.latitude;
    const lng = pilot.longitude;
    if (!lat || !lng) {
      return;
    }
    const context = getContext(this) as common.UIAbilityContext;
    LocationService.getCurrentLocation(context).then((loc) => {
      if (!loc) {
        return;
      }
      // 卡片可能已经切到别的飞手了，老结果直接丢掉
      if (this.pilot === null || this.pilot.openid !== pilot.openid) {
        return;
      }
      const meters = this.distanceMeters(loc.latitude, loc.longitude, lat, lng);
      if (meters < 1000) {
        this.selfDistance = `${Math.round(meters)}m`;
      } else if (meters < 100000) {
        this.selfDistance = `${(meters / 1000).toFixed(1)}km`;
      } else {
        this.selfDistance = `${Math.round(meters / 1000)}km`;
      }
      console.info(`【飞手信息卡】距我 ${this.selfDistance}`);
    }).catch(() => {
    });
  }

  private distanceMeters(lat1: number, lng1: number, lat2: number, lng2: number): number {
    const earthRadius = 6371000;
    const rad = Math.PI / 180;
    const dLat = (lat2 - lat1) * rad;
    const dLng = (lng2 - lng1) * rad;
    const a = Math.pow(Math.sin(dLat / 2), 2) +
      Math.cos(lat1 * rad) * Math.cos(lat2 * rad) * Math.pow(Math.sin(dLng / 2), 2);
    return 2 * earthRadius * Math.asin(Math.sqrt(a));
  }

  // 展示用距离：优先算出来的真实距离，其次列表值（0m 视为无意义，不展示）
  private distanceToShow(): string {
    if (this.selfDistance !== '') {
      return this.selfDistance;
    }
    const listText = this.pilot?.distanceText ?? '';
    return listText === '0m' ? '' : listText;
  }

  private async prefetchContact(pilot: PilotItem): Promise<void> {
    this.contactLoading = true;
    const openid = pilot.openid;
    const contact = await this.resolveContact(pilot);
    if (this.pilot === null || this.pilot.openid !== openid) {
      return;
    }
    this.contactPhone = contact.phone;
    this.contactWechat = contact.wechatId;
    this.contactLoading = false;
    this.onContactLoaded?.(contact.phone, contact.wechatId);
    console.info(`【飞手信息卡】联系方式 phone=${contact.phone ? '有' : '无'} wechat=${contact.wechatId ? '有' : '无'}`);
  }

  private async copyWechat(): Promise<void> {
    console.info('【飞手信息卡】点击微信按钮');
    const pilot = this.pilot;
    if (pilot === null) {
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
    console.info(`【飞手信息卡】复制微信号：${pilot.nickname}`);
  }

  private async dialPhone(): Promise<void> {
    console.info('【飞手信息卡】点击电话按钮');
    const pilot = this.pilot;
    if (pilot === null) {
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

  build() {
    Column() {
      if (this.pilot !== null) {
        // 头部：头像 + 昵称 + 城市/距离
        Row() {
          Image(this.pilot.avatar)
            .width(52)
            .height(52)
            .borderRadius(26)
            .objectFit(ImageFit.Cover)
          Column() {
            Text(this.pilot.nickname)
              .fontSize(16)
              .fontWeight(600)
              .fontColor($r('app.color.text_title'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')

            Row() {
              Text(this.pilot.city)
                .fontSize(12)
                .fontColor($r('app.color.text_sheet_meta'))
              // 距离：优先"我 → 飞手"的真实距离，拿不到定位时回退列表值
              if (this.distanceToShow() !== '') {
                Text('·')
                  .fontSize(12)
                  .fontColor($r('app.color.text_sheet_meta'))
                  .margin({ left: 4, right: 4 })
                Text(this.distanceToShow())
                  .fontSize(12)
                  .fontColor($r('app.color.text_sheet_meta'))
              }
              Text('·')
                .fontSize(12)
                .fontColor($r('app.color.text_sheet_meta'))
                .margin({ left: 4, right: 4 })
              Text('最近活跃 ' + this.pilot.recentActiveText)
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

        this.InfoRow('认证状态', this.pilot.licenseStatus)
        this.InfoRow('主营业务', this.pilot.businessScopeText)
        this.InfoRow('常用机型', this.pilot.droneModel === '--' ? '' : this.pilot.droneModel)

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
}
