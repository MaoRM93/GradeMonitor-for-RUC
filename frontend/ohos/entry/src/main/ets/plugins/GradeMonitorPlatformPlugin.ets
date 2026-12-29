import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult
} from '@ohos/flutter_ohos';
import { common, Want } from '@kit.AbilityKit';
import { asset } from '@kit.AssetStoreKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';

const CHANNEL_NAME = 'com.grademonitor.app/ohos_platform';
const textEncoder = new util.TextEncoder();
const textDecoder = util.TextDecoder.create('utf-8');

function toBytes(value: string): Uint8Array {
  return textEncoder.encodeInto(value);
}

function fromBytes(value: Uint8Array): string {
  return textDecoder.decodeToString(value);
}

/**
 * GradeMonitor 原生 HarmonyOS 平台通道插件。
 * 提供沙箱目录、设备形态、Asset Store Kit 安全存储及外链跳转。
 */
export default class GradeMonitorPlatformPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private context: common.UIAbilityContext | null = null;

  constructor(context?: common.UIAbilityContext) {
    if (context) {
      this.context = context;
    }
  }

  getUniqueClassName(): string {
    return 'GradeMonitorPlatformPlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'init':
        this.handleInit(result);
        break;
      case 'openUrl':
        this.handleOpenUrl(call.argument('url') as string, result);
        break;
      case 'readSecureValue':
        this.handleReadSecureValue(call.argument('key') as string, result);
        break;
      case 'writeSecureValue':
        this.handleWriteSecureValue(
          call.argument('key') as string,
          call.argument('value') as string,
          result
        );
        break;
      case 'deleteSecureValue':
        this.handleDeleteSecureValue(call.argument('key') as string, result);
        break;
      case 'flushSecureWrites':
        result.success(null);
        break;
      case 'updateScheduleWidget':
        // FormKit 卡片快照更新将在绑定 formExtensionAbility 后接通
        result.success(false);
        break;
      case 'clearScheduleWidget':
        result.success(false);
        break;
      default:
        result.notImplemented();
        break;
    }
  }

  private handleInit(result: MethodResult): void {
    if (!this.context) {
      result.error('NO_CONTEXT', 'UIAbilityContext is unavailable', null);
      return;
    }
    const payload = new Map<string, Object>();
    payload.set('filesDir', this.context.filesDir);
    payload.set('cacheDir', this.context.cacheDir);
    payload.set('deviceType', deviceInfo.deviceType ?? 'unknown');
    result.success(payload);
  }

  private handleOpenUrl(rawUrl: string | undefined, result: MethodResult): void {
    if (!this.context || !rawUrl) {
      result.success(false);
      return;
    }
    const trimmed = rawUrl.trim();
    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      result.success(false);
      return;
    }
    const want: Want = {
      action: 'ohos.want.action.viewData',
      entities: ['entity.system.browsable'],
      uri: trimmed
    };
    this.context.startAbility(want).then(() => {
      result.success(true);
    }).catch(() => {
      result.success(false);
    });
  }

  private handleReadSecureValue(key: string | undefined, result: MethodResult): void {
    if (!key || key.trim().length === 0) {
      result.success(null);
      return;
    }
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, toBytes(key));
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    asset.query(query).then((res: Array<asset.AssetMap>) => {
      if (!res || res.length === 0) {
        result.success(null);
        return;
      }
      const secret = res[0].get(asset.Tag.SECRET) as Uint8Array | undefined;
      result.success(secret ? fromBytes(secret) : null);
    }).catch(() => {
      result.success(null);
    });
  }

  private handleWriteSecureValue(
    key: string | undefined,
    value: string | undefined,
    result: MethodResult
  ): void {
    if (!key || key.trim().length === 0 || value === undefined) {
      result.success(false);
      return;
    }
    const attr: asset.AssetMap = new Map();
    attr.set(asset.Tag.ALIAS, toBytes(key));
    attr.set(asset.Tag.SECRET, toBytes(value));
    attr.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    attr.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
    asset.add(attr).then(() => {
      result.success(true);
    }).catch(() => {
      result.success(false);
    });
  }

  private handleDeleteSecureValue(key: string | undefined, result: MethodResult): void {
    if (!key || key.trim().length === 0) {
      result.success(false);
      return;
    }
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, toBytes(key));
    asset.remove(query).then(() => {
      result.success(true);
    }).catch(() => {
      result.success(false);
    });
  }
}
