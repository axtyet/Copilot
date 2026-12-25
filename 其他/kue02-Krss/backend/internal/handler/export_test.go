package handler

// Export for testing
type SummarizeResponse = summarizeResponse
type TranslateResponse = translateResponse
type ClearCacheResponse = clearCacheResponse
type BatchCachedTranslationResponse = batchCachedTranslationResponse
type BatchEntryBriefResponse = batchEntryBriefResponse
type BatchEntryBriefItem = batchEntryBriefItem
type BriefWarmResponse = briefWarmResponse
type UpdateProfileResponse = updateProfileResponse
type UserResponse = userResponse
type DomainRateLimitResponse = domainRateLimitResponse
type DomainRateLimitListResponse = domainRateLimitListResponse
type EntryResponse = entryResponse
type ReadableContentResponse = readableContentResponse
type EntryListResponse = entryListResponse
type EntryCountResponse = entryCountResponse
type RecommendListResponse = recommendListResponse
type RecommendEntryResponse = recommendEntryResponse
type RecommendMeta = recommendMeta
type OpenEntryResponse = openEntryResponse
type ReadCompleteResponse = readCompleteResponse
type NotInterestedResponse = notInterestedResponse
type InterestedResponse = interestedResponse
type StarredCountResponse = starredCountResponse
type ViewMatchedFeedsResponse = viewMatchedFeedsResponse
type ViewMatchedFeedItem = viewMatchedFeedItem
type EntryClearResponse = entryClearResponse
type UnreadCountsResponse = unreadCountsResponse
type FeedConflictResponse = feedConflictResponse
type FeedResponse = feedResponse
type FeedPreviewResponse = feedPreviewResponse
type FolderResponse = folderResponse
type ImportStartedResponse = importStartedResponse
type ImportCancelledResponse = importCancelledResponse
type AuthStatusResponse = authStatusResponse
type AuthResponseDTO = authResponse
type AISettingsResponse = aiSettingsResponse
type UISettingsResponse = uiSettingsResponse
type SettingsImportResponse = settingsImportResponse
type NetworkTestResponse = networkTestResponse
type GeneralSettingsResponse = generalSettingsResponse
type AppearanceSettingsResponse = appearanceSettingsResponse
type CacheSettingsResponse = cacheSettingsResponse
type AITestResponse = aiTestResponse
type FilterResponse = filterResponse
type FilterListResponse = filterListResponse
type FilterPreviewResponse = filterPreviewResponse
type FilterRevertResponse = filterRevertResponse
type FilterMatchesResponse = filterMatchesResponse

var NewFeedHandlerHelper = NewFeedHandler
var NewEntryHandlerHelper = NewEntryHandler
var NewFolderHandlerHelper = NewFolderHandler
var NewAuthHandlerHelper = NewAuthHandler
var NewSettingsHandlerHelper = NewSettingsHandler
var NewAIHandlerHelper = NewAIHandler
var NewDomainRateLimitHandlerHelper = NewDomainRateLimitHandler
var NewOPMLHandlerHelper = NewOPMLHandler
var NewIconHandlerHelper = NewIconHandler
var NewProxyHandlerHelper = NewProxyHandler
var NewProxySourceHandlerHelper = NewProxySourceHandler
var NewFilterHandlerHelper = NewFilterHandler

var WriteServiceError = writeServiceError
var RealtimeDial = &realtimeDial
var RealtimeDialURL = realtimeDialURL

// SetRealtimeMaxAudioBytesForTest 临时收窄 Realtime PCM 累积上限，返回恢复函数（非并行测试用）。
func SetRealtimeMaxAudioBytesForTest(n int) func() {
	old := ttsRealtimeMaxAudioBytes
	ttsRealtimeMaxAudioBytes = n
	return func() { ttsRealtimeMaxAudioBytes = old }
}

var IDPtrToString = idPtrToString
var Itoa = itoa
var TruncatePreviewContent = truncatePreviewContent
var ToFeedPreviewResponse = toFeedPreviewResponse
