require "application_system_test_case"

class QuizConfirmationBrowserTest < ApplicationSystemTestCase
  test "dirty quiz cancels departure and resumes only explicitly approved GET" do
    owner = User.create!(email: "quiz-confirmation-#{SecureRandom.hex(4)}@example.test",
                         role: "owner", password: "safe-long-synthetic-password-2026")
    intake = ProjectIntake.create!(
      title: "Synthetic quiz navigation", project_type: "website",
      goal: "Fictional website enquiry form", demo_consent_at: Time.current
    )
    visit sign_in_path
    fill_in "Email address", with: owner.email
    fill_in "Password", with: "safe-long-synthetic-password-2026"
    click_button "Sign in"
    assert_current_path workspace_path
    source = project_intake_quiz_path(intake, step: "outcome")
    destination = project_intake_quiz_path(intake, step: "features")
    visit source
    fill_in "quiz_other_text", with: "Synthetic unsaved answer"
    assert_selector "[data-quiz-live-target='state'][data-dirty='true']"

    page.execute_script("window.Turbo.visit(arguments[0])", destination)
    assert_selector "dialog.wa-confirm-dialog[open][data-wa-confirm-kind='discard']"
    find("dialog.wa-confirm-dialog [data-wa-page-dialog-target='keepEditing']").click
    assert_no_selector "dialog.wa-confirm-dialog[open]"
    assert_current_path source
    assert_field "quiz_other_text", with: "Synthetic unsaved answer"

    page.execute_script("window.Turbo.visit(arguments[0])", destination)
    assert_selector "dialog.wa-confirm-dialog[open]"
    page.execute_script("document.getElementById('quiz_other_text').value = 'Newer unsaved answer'")
    find("dialog.wa-confirm-dialog [data-action='wa-page-dialog#confirmDiscard']").click
    assert_no_selector "dialog.wa-confirm-dialog[open]"
    assert_current_path source
    assert_field "quiz_other_text", with: "Newer unsaved answer"

    page.execute_script("window.Turbo.visit(arguments[0])", destination)
    assert_selector "dialog.wa-confirm-dialog[open]"
    find("dialog.wa-confirm-dialog [data-action='wa-page-dialog#confirmDiscard']").click
    assert_current_path destination
    assert_no_selector "dialog.wa-confirm-dialog[open]"
    assert_equal 0, intake.intake_answers.count
  end
end
