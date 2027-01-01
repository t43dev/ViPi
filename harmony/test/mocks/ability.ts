export const ConfigurationConstant = { ColorMode: { COLOR_MODE_NOT_SET: -1, COLOR_MODE_DARK: 0, COLOR_MODE_LIGHT: 1 } };
export const bundleManager = {
  BundleFlag: { GET_BUNDLE_INFO_DEFAULT: 0, GET_BUNDLE_INFO_WITH_APPLICATION: 1 },
  getBundleInfoForSelfSync: () => ({ versionCode: 1000, appInfo: { accessTokenId: 1 } }),
};
export const granted = { microphone: true };
export const abilityAccessCtrl = {
  GrantStatus: { PERMISSION_DENIED: -1, PERMISSION_GRANTED: 0 },
  createAtManager: () => ({ checkAccessTokenSync: () => (granted.microphone ? 0 : -1) }),
};
export type common = any; export type Configuration = any; export type EnvironmentCallback = any; export type Want = any;
export const common = {};
