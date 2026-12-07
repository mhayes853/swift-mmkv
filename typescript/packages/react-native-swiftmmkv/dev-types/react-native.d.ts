declare module 'react-native' {
  export interface TurboModule {
    getConstants?(): Record<string, unknown>;
  }

  export const TurboModuleRegistry: {
    get<T extends TurboModule>(name: string): T | null;
    getEnforcing<T extends TurboModule>(name: string): T;
  };

  export type AppStateStatus =
    | 'active'
    | 'background'
    | 'inactive'
    | 'unknown'
    | 'extension';

  export interface NativeEventSubscription {
    remove(): void;
  }

  export const AppState: {
    readonly currentState: AppStateStatus;
    addEventListener(
      type: 'change',
      listener: (state: AppStateStatus) => void,
    ): NativeEventSubscription;
  };
}
