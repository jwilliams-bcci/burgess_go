import {sendPushToUser} from "../utils/pushHelper";
import * as logger from "firebase-functions/logger";
import {DocumentData} from "firebase-admin/firestore";

/**
 * Sends a push notification when an inspection status transitions.
 * @param {string} inspectionId The Firestore inspection document ID.
 * @param {DocumentData} before Document state before the write.
 * @param {DocumentData} after Document state after the write.
 */
export async function handleStatusChange(
  inspectionId: string,
  before: DocumentData,
  after: DocumentData
): Promise<void> {
  const superId = after.superintendentSecurityUserId;
  if (!superId) {
    logger.warn(
      `Inspection ${inspectionId} status changed, ` +
      "but superintendentSecurityUserId is missing/null."
    );
    return;
  }

  logger.info(
    `Handling status change for inspection ${inspectionId} ` +
    `(superId=${superId}): statusId ${before.inspectionStatusId} -> ` +
    `${after.inspectionStatusId}, isComplete ${before.isComplete} -> ` +
    `${after.isComplete}`
  );

  const type = after.inspectionType || "Inspection";
  const inspector = after.inspector || "An inspector";
  const resolution = after.resolution || "View app for details";
  const locationId = after.locationId != null ? String(after.locationId) : "";
  const statusDataPayload = {
    type: "status_update",
    inspectionId,
    locationId,
    inspectionType: String(type),
  };

  // 1. SCHEDULED (inspectionStatusId is 1)
  // Handles both brand new creations (before is empty) and updates
  if (before.inspectionStatusId !== 1 && after.inspectionStatusId === 1) {
    await sendPushToUser(
      superId,
      "Inspection Confirmed 📅",
      `Your ${type} inspection is confirmed!`,
      statusDataPayload
    );
  }

  // 2. ASSIGNED (inspectionStatusId changes to 2)
  if (before.inspectionStatusId !== 2 && after.inspectionStatusId === 2) {
    await sendPushToUser(
      superId,
      "Inspector Assigned 👷‍♂️",
      `${inspector} will be performing your ${type} inspection.`,
      statusDataPayload
    );
  }

  // 3. STARTED (submission.startTime is recorded)
  const beforeStartTime = before.submission?.startTime;
  const afterStartTime = after.submission?.startTime;

  if (!beforeStartTime && afterStartTime) {
    await sendPushToUser(
      superId,
      "Inspection Started ▶️",
      `Your ${type} inspection has started.`,
      statusDataPayload
    );
  }

  // 4. COMPLETED (isComplete flag is flipped to true)
  if (before.isComplete !== true && after.isComplete === true) {
    await sendPushToUser(
      superId,
      "Inspection Completed ✅",
      `Your ${type} inspection has been updated. Resolution: ${resolution}`,
      statusDataPayload
    );
  }
}
