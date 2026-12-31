#ifndef T800_CAMERA_H
#define T800_CAMERA_H

#include <Config.h>

#include <utils/xMaths.h>

namespace t850 {
  class SplineAgent;
}
class Camera {
public:
	Camera();

	void	InitPerspective(XVECTOR3 position,float fov,float ratio,float np,float fp,bool lf=true);
	void	InitOrtho(XVECTOR3 position, float w, float h, float np, float fp, bool lf = true);
	void	CreatePojectionPerspective();
	void	CreatePojectionOrtho();
	void    CreatePojection();
	float	ProjectionFov() const;
	bool	SetViewportSize(int width, int height);
	void	SetPortraitHorizontalFov(bool enabled);

	void	SetLookAt(XVECTOR3 v);

	void	MoveForward(float dt);
	void	MoveBackward(float dt);
	void	StrafeLeft(float dt);
	void	StrafeRight(float dt);
	void	MoveUp(float dt);
	void	MoveDown(float dt);

	void	MoveYaw(float f);
	void	MovePitch(float f);
	void	MoveRoll(float f);

	void	Update(float dt);
	void	Reset();

	void	SetFov(float f);
	void	SetRatio(float r);
	void	SetPlanes(float n, float f);

  const t850::SplineAgent* m_agent;
  void AttachAgent(const t850::SplineAgent& agent);
  t850::SplineAgent* DettachAgent();

	float		Fov;
	float		AspectRatio;
	float		NPlane;
	float		FPlane;

	float		Yaw;
	float		Pitch;
	float		Roll;

	float		MaxRoll;
	float		MaxPitch;
	float		MaxYaw;

	float		Speed;
	float		Friction;

	float		Width;
	float		Height;

	bool		LeftHanded;
	bool		Ortho;
	// Upright phone rule: when enabled, aspect < 1 treats Fov as horizontal and
	// widens the vertical projection FOV. Off by default so desktop and editor
	// cameras keep vertical FOV at every aspect ratio.
	bool		PortraitHorizontalFov;

  XVECTOR3  LastFrameEye;
	XVECTOR3	Eye;
	XVECTOR3	Look;
	XVECTOR3	Right;
	XVECTOR3	Up;

	XVECTOR3	Velocity;

	XMATRIX44	Position;
	XMATRIX44	RotX;
	XMATRIX44	RotY;
	XMATRIX44	RotZ;

	XMATRIX44	View;
	XMATRIX44	Projection;
	XMATRIX44	VP;

  bool m_externalControl;
  bool m_lookAtCenter;

	static const	XVECTOR3	LookConstCameraSpace;
	static const	XVECTOR3	RightConstCameraSpace;
	static const	XVECTOR3	UpConstCameraSpace;
};


#endif

