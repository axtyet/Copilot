package db

// Export for testing
var BuildDSN = buildDSN

// MigrateAddSearchText 暴露迁移 46 的内部实现，供「列已存在但值为空仍需回填」的回归测试调用。
var MigrateAddSearchText = migrateAddSearchText

// MigrateTranslateChannelsToPlugins 暴露迁移 95 的内部实现，供旧值迁移回归测试调用。
var MigrateTranslateChannelsToPlugins = migrateTranslateChannelsToPlugins
