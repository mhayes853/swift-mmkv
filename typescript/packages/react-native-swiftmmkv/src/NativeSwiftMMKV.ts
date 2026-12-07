import type { TurboModule } from 'react-native';
import { TurboModuleRegistry } from 'react-native';

export interface Spec extends TurboModule {
  install(): boolean;
  defaultDirectory(): string;
  appGroupDirectory(identifier: string): string | null;
}

export default TurboModuleRegistry.getEnforcing<Spec>('SwiftMMKV');
