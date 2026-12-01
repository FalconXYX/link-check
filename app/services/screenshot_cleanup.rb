# Deletes each check's screenshot and page text 30 days after the check. Verdicts and reasons stay.
# The daily job (CronController) runs it.
module ScreenshotCleanup
  KEEP = 30.days
  BATCH = 500

  module_function

  # The number of checks cleared. Storage goes first, so a failed delete is tried again the next day.
  def run
    cleared = 0
    old = Check.where(created_at: ...KEEP.ago).where("screenshot_path IS NOT NULL OR text_excerpt IS NOT NULL")
    old.in_batches(of: BATCH) do |batch|
      ScreenshotStore.delete(batch.where.not(screenshot_path: nil).pluck(:screenshot_path))
      cleared += batch.update_all(screenshot_path: nil, text_excerpt: nil)
    end
    cleared
  end
end
