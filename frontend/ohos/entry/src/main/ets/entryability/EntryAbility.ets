import { FlutterAbility, FlutterEngine } from '@ohos/flutter_ohos';
import GradeMonitorPlatformPlugin from '../plugins/GradeMonitorPlatformPlugin';

export default class EntryAbility extends FlutterAbility {
  configureFlutterEngine(flutterEngine: FlutterEngine): void {
    super.configureFlutterEngine(flutterEngine);
    flutterEngine.getPlugins()?.add(new GradeMonitorPlatformPlugin(this.context));
  }
}
